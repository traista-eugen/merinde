package api

import (
	"bytes"
	"context"
	"encoding/binary"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/traista-eugen/merinde/server/internal/photos"
	"github.com/traista-eugen/merinde/server/internal/testdb"
)

// testJPEG is a small picture of our own.
var testJPEG = jpegOf(60, 40)

func jpegOf(width, height int) string {
	m := image.NewRGBA(image.Rect(0, 0, width, height))
	for i := range width * height {
		m.SetRGBA(i%width, i/width, color.RGBA{byte(i), 120, 40, 255})
	}
	var b bytes.Buffer
	if err := jpeg.Encode(&b, m, nil); err != nil {
		panic(err)
	}
	return b.String()
}

const newPhoto = "aaaaaaaa-0000-0000-0000-0000000000e9"

func add(id string) string { return "/v1/photos?kind=recipe&id=" + id }

// picture asks for one and returns its bytes.
func (s *server) picture(path, token string) (raw []byte, header http.Header) {
	s.t.Helper()
	r, _ := http.NewRequest("GET", s.URL+path, nil)
	r.Header.Set("Authorization", "Bearer "+token)
	res, err := s.Client().Do(r)
	if err != nil {
		s.t.Fatal(err)
	}
	defer res.Body.Close()
	raw, err = io.ReadAll(res.Body)
	if err != nil || res.StatusCode != 200 {
		s.t.Errorf("%s: %d %v", path, res.StatusCode, err)
	}
	return raw, res.Header
}

func widthOf(t *testing.T, raw []byte) int {
	t.Helper()
	c, err := jpeg.DecodeConfig(bytes.NewReader(raw))
	if err != nil {
		t.Error(err)
	}
	return c.Width
}

func TestAPhotoFromPhoneToPhone(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	answer := h.want("POST", add(strings.ToUpper(newPhoto)), h.ana, jpegOf(1200, 900), 200)
	h.is("stored", answer, `{"id": "`+newPhoto+`", "kind": "recipe", "width": 1200, "height": 900}`)

	// Everyone in the household sees it.
	full, header := h.picture("/v1/photos/"+newPhoto, h.ioana)
	small, _ := h.picture("/v1/photos/"+newPhoto+"?size=small", h.ioana)
	if widthOf(t, full) != 1200 || widthOf(t, small) != 400 {
		t.Errorf("widths %d and %d", widthOf(t, full), widthOf(t, small))
	}
	for name, want := range map[string]string{"Content-Type": "image/jpeg", "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"} {
		if got := header.Get(name); got != want {
			t.Errorf("%s: %q", name, got)
		}
	}
	h.refused("GET", "/v1/photos/"+newPhoto+"?size=huge", h.ana, "", 400, "invalid_request")
	if got := h.sql(`select created_by || ' ' || bytes from public.photo where id = $1`, newPhoto); got != h.anaID+" "+strconv.Itoa(len(full)) {
		t.Errorf("the row: %s", got)
	}

	// Deleted by someone else, it can't be opened any more. Its files stay for the backup.
	h.want("DELETE", "/v1/photos/"+newPhoto, h.ioana, "", 204)
	h.want("DELETE", "/v1/photos/"+newPhoto, h.ioana, "", 204)
	h.refused("GET", "/v1/photos/"+newPhoto, h.ana, "", 404, "gone")
	h.refused("GET", "/v1/photos/"+newPhoto+"?size=small", h.ana, "", 404, "gone")
	if !h.hasFiles(newPhoto) {
		t.Error("the program deleted the files itself")
	}
}

func (h *homes) hasFiles(id string) bool {
	for _, small := range []bool{false, true} {
		f, err := h.photos.Open(testdb.UUID(h.t, "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"), testdb.UUID(h.t, id), small)
		if err != nil {
			return false
		}
		f.Close()
	}
	return true
}

func TestAPhotoIsStoredOnce(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	first := h.want("POST", add(newPhoto), h.ana, testJPEG, 200)
	before, _ := h.picture("/v1/photos/"+newPhoto, h.ana)
	// After a lost answer, and with something else under the same id: a photo never changes.
	h.is("sent again", h.want("POST", add(newPhoto), h.ana, testJPEG, 200), h.json(first))
	h.is("with another picture", h.want("POST", add(newPhoto), h.ioana, jpegOf(90, 90), 200), h.json(first))
	if after, _ := h.picture("/v1/photos/"+newPhoto, h.ana); !bytes.Equal(before, after) {
		t.Error("the picture changed")
	}
	// At the same moment.
	var all sync.WaitGroup
	for _, who := range []string{h.ana, h.ana, h.ioana, h.ioana} {
		all.Go(func() { h.want("POST", add(nowhere), who, testJPEG, 200) })
	}
	all.Wait()
	if n := h.sql(`select count(*) from public.photo where id in ($1, $2)`, newPhoto, nowhere); n != "2" {
		t.Errorf("%s rows", n)
	}

	// A restore can bring the row without its files. Then the phone may send the picture again.
	h.want("POST", add(anasOther), h.ana, testJPEG, 200)
	h.removeFiles(anasOther)
	h.refused("GET", "/v1/photos/"+anasOther, h.ana, "", 404, "gone")
	h.is("the files again", h.want("POST", add(anasOther), h.ana, jpegOf(80, 60), 200), `{"id": "`+anasOther+`", "kind": "recipe", "width": 80, "height": 60}`)
	if raw, _ := h.picture("/v1/photos/"+anasOther, h.ana); widthOf(t, raw) != 80 {
		t.Error("not the picture that was sent")
	}

	// A damaged one too, or the backup would never have it.
	bytesOf := func() string { return h.sql(`select bytes from public.photo where id = $1`, anasOther) }
	path := h.fileOf(anasOther)
	if err := os.Truncate(path, 300); err != nil {
		t.Fatal(err)
	}
	h.want("POST", add(anasOther), h.ana, jpegOf(80, 60), 200)
	if raw, _ := h.picture("/v1/photos/"+anasOther, h.ana); widthOf(t, raw) != 80 || strconv.Itoa(len(raw)) != bytesOf() {
		t.Errorf("a damaged one isn't put right: %d bytes, and its row says %s", len(raw), bytesOf())
	}

	// The program ends after it has written a lost picture, before the row knows of its size.
	if _, err := h.photos.Save(testdb.UUID(t, "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"), testdb.UUID(t, anasOther), []byte(jpegOf(200, 50))); err != nil {
		t.Fatal(err)
	}
	h.is("the row follows", h.want("POST", add(anasOther), h.ana, jpegOf(200, 50), 200), `{"id": "`+anasOther+`", "kind": "recipe", "width": 200, "height": 50}`)
	if raw, _ := h.picture("/v1/photos/"+anasOther, h.ana); strconv.Itoa(len(raw)) != bytesOf() {
		t.Errorf("%d bytes, and its row says %s", len(raw), bytesOf())
	}
}

func (h *homes) removeFiles(id string) {
	h.t.Helper()
	if err := os.Remove(h.fileOf(id)); err != nil {
		h.t.Fatal(err)
	}
}

func (h *homes) fileOf(id string) string {
	h.t.Helper()
	f, err := h.photos.Open(testdb.UUID(h.t, "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"), testdb.UUID(h.t, id), false)
	if err != nil {
		h.t.Fatal(err)
	}
	f.Close()
	return f.Name()
}

// The file is there before its row. If the program ends in between, it is as if nothing was sent.
func TestAFileWithoutItsRow(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	home := testdb.UUID(t, "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
	if _, err := h.photos.Save(home, testdb.UUID(t, newPhoto), []byte(testJPEG)); err != nil {
		t.Fatal(err)
	}
	h.refused("GET", "/v1/photos/"+newPhoto, h.ana, "", 404, "gone")
	h.want("POST", add(newPhoto), h.ana, testJPEG, 200)
	h.picture("/v1/photos/"+newPhoto, h.ana)
}

// Nobody learns that another household has a photo: every answer is the same as for an id nobody has.
func TestNobodyElseSeesAPhoto(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	for _, size := range []string{"", "?size=small"} {
		_, hers, _ := h.do("GET", "/v1/photos/"+anasPhoto+size, h.bogdan, "")
		_, nobodys, _ := h.do("GET", "/v1/photos/"+nowhere+size, h.bogdan, "")
		h.is("someone else's photo", hers, h.json(nobodys))
		h.refused("GET", "/v1/photos/"+anasPhoto+size, h.bogdan, "", 404, "gone")
		h.refused("GET", "/v1/photos/"+anasPhoto+size, "", "", 401, "not_signed_in")
	}
	// The same id is free for him, and stands for his own picture.
	h.is("his own", h.want("POST", add(anasPhoto), h.bogdan, jpegOf(90, 90), 200), `{"id": "`+anasPhoto+`", "kind": "recipe", "width": 90, "height": 90}`)
	if his, _ := h.picture("/v1/photos/"+anasPhoto, h.bogdan); widthOf(t, his) != 90 {
		t.Error("not his picture")
	}
	if hers, _ := h.picture("/v1/photos/"+anasPhoto, h.ana); widthOf(t, hers) != 60 {
		t.Error("not her picture")
	}

	// Someone who left, without a household and in another one.
	h.picture("/v1/photos/"+anasPhoto, h.ioana)
	h.exec(`delete from public.member where user_id = '` + h.ioanaID + `'`)
	h.refused("GET", "/v1/photos/"+anasPhoto, h.ioana, "", 403, "no_household")
	h.exec(`insert into public.member (household_id, user_id) values ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '` + h.ioanaID + `')`)
	h.refused("GET", "/v1/photos/"+anasOther, h.ioana, "", 404, "gone")

	// Paths instead of ids.
	for _, bad := range []string{"..%2f..%2fetc%2fpasswd", "%2e%2e", anasPhoto + ".jpg", "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa%2f" + anasPhoto, "%00"} {
		h.refused("GET", "/v1/photos/"+bad, h.ana, "", 400, "invalid_request")
		h.refused("DELETE", "/v1/photos/"+bad, h.ana, "", 400, "invalid_request")
		h.refused("POST", add(bad), h.ana, testJPEG, 400, "invalid_request")
	}
}

func TestPhotosThatAreRefused(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	huge := []byte(testJPEG)
	size := bytes.Index(huge, []byte{0xff, 0xc0})
	binary.BigEndian.PutUint32(huge[size+5:], 0xffffffff)
	for name, c := range map[string]struct {
		path, body, code string
		status           int
	}{
		"not a JPEG":              {add(newPhoto), "a photo, honestly", "invalid_request", 400},
		"nothing":                 {add(newPhoto), "", "invalid_request", 400},
		"a damaged one":           {add(newPhoto), testJPEG[:len(testJPEG)-20], "invalid_request", 400},
		"over 4 MB":               {add(newPhoto), testJPEG + strings.Repeat("x", photos.MaxBytes), "too_large", 413},
		"huge in a small file":    {add(newPhoto), string(huge), "too_large", 413},
		"without an id":           {"/v1/photos?kind=recipe", testJPEG, "invalid_request", 400},
		"without a kind":          {"/v1/photos?id=" + newPhoto, testJPEG, "invalid_request", 400},
		"a kind that isn't there": {"/v1/photos?kind=receipt&id=" + newPhoto, testJPEG, "invalid_request", 400},
	} {
		t.Log(name)
		h.refused("POST", c.path, h.ana, c.body, c.status, c.code)
	}
	// Exactly 4 MB is fine: what comes after the end of the picture isn't kept.
	h.want("POST", add(nowhere), h.ana, testJPEG+strings.Repeat("x", photos.MaxBytes-len(testJPEG)), 200)
	if raw, _ := h.picture("/v1/photos/"+nowhere, h.ana); len(raw) > 100_000 {
		t.Errorf("%d bytes were kept", len(raw))
	}
	if n := h.sql(`select count(*) from public.photo where id = $1`, newPhoto); n != "0" || h.hasFiles(newPhoto) {
		t.Errorf("something of a refused photo is there: %s", n)
	}
}

func TestAFullDiskStopsOnlyNewPhotos(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	h.photos.Free = func() (uint64, error) { return photos.MinFree - 1, nil }
	h.refused("POST", add(newPhoto), h.ana, testJPEG, 507, "no_space")
	h.want("POST", add(anasPhoto), h.ana, testJPEG, 200) // it is stored already
	h.picture("/v1/photos/"+anasPhoto, h.ana)
	h.want("PATCH", "/v1/pantry/"+anasMilk, h.ana, `{"quantity": 1}`, 200)
	h.want("DELETE", "/v1/photos/"+anasPhoto, h.ana, "", 204)
	h.photos.Free = func() (uint64, error) { return photos.MinFree, nil }
	h.want("POST", add(newPhoto), h.ana, testJPEG, 200)
}

// Someone moves to another household while their photo is on its way: it was taken for the first one.
func TestMovingDuringAnUpload(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	h.photos.Free = func() (uint64, error) { // asked just before a picture is stored
		h.exec(`update public.member set household_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb' where user_id = '` + h.ioanaID + `'`)
		return photos.MinFree, nil
	}
	h.refused("POST", add(newPhoto), h.ioana, testJPEG, 404, "gone")
	if got := h.sql(`select count(*) from public.photo where id = '` + newPhoto + `'`); got != "0" {
		t.Errorf("%s rows", got)
	}
}

func TestWithoutAPhotosFolder(t *testing.T) {
	t.Parallel()
	var inside *api
	h := furnish(newServerWith(t, func(a *api, _ *http.Server) { inside = a }))
	inside.photos = nil
	h.refused("POST", add(newPhoto), h.ana, testJPEG, 503, "unavailable")
	h.refused("GET", "/v1/photos/"+anasPhoto, h.ana, "", 503, "unavailable")
}

func TestTooManyUploadsAtOnce(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	ana := testdb.UUID(t, h.anaID)
	one, _ := h.photos.Arrive(ana)
	defer one()
	two, ok := h.photos.Arrive(ana)
	if !ok {
		t.Fatal("two at once are allowed")
	}
	// Refused before the picture is read: this one never comes.
	never, end := io.Pipe()
	defer end.Close()
	r, _ := http.NewRequest("POST", h.URL+add(newPhoto), never)
	r.Header.Set("Authorization", "Bearer "+h.ana)
	r.ContentLength = 1 << 20
	res, err := h.Client().Do(r)
	if err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
	if res.StatusCode != 503 || res.Header.Get("Retry-After") == "" {
		t.Errorf("%d, Retry-After %q", res.StatusCode, res.Header.Get("Retry-After"))
	}
	h.want("POST", add(newPhoto), h.ioana, testJPEG, 200) // she isn't in the way of others
	two()
	h.want("POST", add(nowhere), h.ana, testJPEG, 200)
}

// One upload is at work at a time, until its row is written.
func TestUploadsTakeTurns(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	var mu sync.Mutex
	begun := 0
	h.photos.Free = func() (uint64, error) { // asked at the beginning of each
		mu.Lock()
		defer mu.Unlock()
		if rows := h.sql(`select count(*) from public.photo where id::text like 'dddddddd%'`); rows != strconv.Itoa(begun) {
			t.Errorf("%d began before, and %s are done", begun, rows)
		}
		begun++
		return photos.MinFree, nil
	}
	var all sync.WaitGroup
	for i, who := range []string{h.ana, h.ana, h.ioana, h.ioana, h.bogdan, h.bogdan} {
		all.Go(func() { h.want("POST", add("dddddddd-0000-0000-0000-00000000000"+strconv.Itoa(i)), who, testJPEG, 200) })
	}
	all.Wait()

	// So two different pictures under one id, at the same moment, are never mixed: the first one stays.
	h.photos.Free = func() (uint64, error) { return photos.MinFree, nil }
	for i := range 10 {
		id := "eeeeeeee-0000-0000-0000-00000000000" + strconv.Itoa(i)
		for _, c := range []struct {
			who           string
			width, height int
		}{{h.ana, 300, 100}, {h.ioana, 100, 300}} {
			all.Go(func() { h.want("POST", add(id), c.who, jpegOf(c.width, c.height), 200) })
		}
		all.Wait()
		full, _ := h.picture("/v1/photos/"+id, h.ana)
		small, _ := h.picture("/v1/photos/"+id+"?size=small", h.ana)
		if row := h.sql(`select width from public.photo where id = $1`, id); widthOf(t, full) != widthOf(t, small) || row != strconv.Itoa(widthOf(t, full)) {
			t.Fatalf("widths: %d, small %d, row %s", widthOf(t, full), widthOf(t, small), row)
		}
	}
}

// An upload may take longer than other requests, but not forever. One that is cut off isn't a bad picture: the phone
// would give up on it.
func TestASlowUpload(t *testing.T) {
	t.Parallel()
	s := newServerWith(t, func(a *api, _ *http.Server) { a.photoTime = 2 * time.Second })
	h := furnish(s)
	for name, http2 := range map[string]bool{"HTTP/1.1": false, "HTTP/2": true} {
		slow := httptest.NewUnstartedServer(s.Config.Handler)
		slow.Config.ReadTimeout, slow.Config.WriteTimeout = 300*time.Millisecond, 300*time.Millisecond
		slow.EnableHTTP2 = http2
		slow.StartTLS()
		defer slow.Close()
		// send sends half of the picture, waits, and then sends the rest or gives up.
		send := func(wait time.Duration, rest string) (int, string) {
			body, w := io.Pipe()
			r, _ := http.NewRequest("POST", slow.URL+add(newPhoto), body)
			r.ContentLength = int64(len(testJPEG))
			r.Header.Set("Authorization", "Bearer "+h.ana)
			go func() {
				io.WriteString(w, testJPEG[:300])
				time.Sleep(wait)
				io.WriteString(w, rest)
				w.Close()
			}()
			res, err := slow.Client().Do(r)
			if err != nil {
				return 0, err.Error()
			}
			defer res.Body.Close()
			if want := map[bool]int{false: 1, true: 2}[http2]; res.ProtoMajor != want {
				t.Errorf("%s: it was %s", name, res.Proto)
			}
			answer, _ := io.ReadAll(res.Body)
			return res.StatusCode, string(answer)
		}
		if status, answer := send(800*time.Millisecond, testJPEG[300:]); status != 200 {
			t.Errorf("%s, slow: %d %s", name, status, answer)
		}
		h.want("DELETE", "/v1/photos/"+newPhoto, h.ana, "", 204)
		start := time.Now()
		if status, answer := send(6*time.Second, ""); status != 0 && (status != 503 || !strings.Contains(answer, `"unavailable"`)) {
			t.Errorf("%s, too slow: %d %s", name, status, answer)
		}
		if took := time.Since(start); took > 5*time.Second {
			t.Errorf("%s: it waited %v", name, took)
		}
	}
	// Whatever the phone heard, the server took none of them for a bad picture.
	if log := h.log.String(); strings.Contains(log, `"route":"POST /v1/photos","status":400`) || !strings.Contains(log, `"route":"POST /v1/photos","status":503`) {
		t.Errorf("log: %s", log)
	}
	if n := h.sql(`select count(*) from public.photo where id = $1`, newPhoto); n != "0" {
		t.Errorf("half a picture was stored")
	}
}

// The program does the hourly clean-up. What counts as used is tested in the database (recipe_photos.test.sql).
func TestUnusedPhotosGo(t *testing.T) {
	t.Parallel()
	var inside *api
	h := furnish(newServerWith(t, func(a *api, _ *http.Server) { inside = a }))
	left := func() string {
		return h.sql(`select string_agg(right(id::text, 2), ' ' order by id) from public.photo`)
	}
	h.want("PATCH", "/v1/recipes/"+anasSoup, h.ana, `{"cover_photo_id": "`+anasPhoto+`", "replaces": null}`, 200)
	h.want("POST", add(newPhoto), h.ana, testJPEG, 200)
	h.exec(`update public.photo set created_at = now() - interval '2 days' where id <> '` + newPhoto + `'`)
	hourly, stop := context.WithCancel(t.Context())
	done := make(chan struct{})
	go func() { (&API{inside: inside}).Clean(hourly); close(done) }()
	for range 200 {
		if left() == "e3 e9" {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	stop()
	<-done
	if got := left(); got != "e3 e9" {
		t.Errorf("a cover, and one sent just now: %s", got)
	}
	h.refused("GET", "/v1/photos/"+anasOther, h.ana, "", 404, "gone")
	if !h.hasFiles(anasOther) {
		t.Error("the program deleted the files itself")
	}

	// Replaced by another, it isn't used any more.
	h.want("PATCH", "/v1/recipes/"+anasSoup, h.ana, `{"cover_photo_id": "`+newPhoto+`", "replaces": "`+anasPhoto+`"}`, 200)
	if err := inside.cleanPhotos(t.Context()); err != nil {
		t.Fatal(err)
	}
	if got := left(); got != "e9" {
		t.Errorf("after another cover: %s", got)
	}
}

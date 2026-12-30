package photos

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"image"
	"image/color"
	"image/jpeg"
	"io/fs"
	"math/rand/v2"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgtype"
)

// made is a picture of our own: red on the left, blue on the right.
func made(t testing.TB, width, height int) []byte {
	t.Helper()
	m := image.NewRGBA(image.Rect(0, 0, width, height))
	for y := range height {
		for x := range width {
			c := color.RGBA{200, 30, 30, 255}
			if x >= width/2 {
				c = color.RGBA{30, 30, 200, 255}
			}
			m.SetRGBA(x, y, c)
		}
	}
	return encoded(t, m)
}

func encoded(t testing.TB, m image.Image) []byte {
	t.Helper()
	var b bytes.Buffer
	if err := jpeg.Encode(&b, m, nil); err != nil {
		t.Fatal(err)
	}
	return b.Bytes()
}

// with puts parts of metadata before everything else.
func with(raw []byte, parts ...[]byte) []byte {
	all := []byte{0xff, 0xd8}
	for _, p := range parts {
		all = append(all, p...)
	}
	return append(all, raw[2:]...)
}

func part(marker byte, text string) []byte {
	return append(binary.BigEndian.AppendUint16([]byte{0xff, marker}, uint16(len(text)+2)), text...)
}

// exif has two entries: the phone's name, and which way up the picture is.
func exif(order binary.AppendByteOrder, orientation uint16) []byte {
	b := []byte("Exif\x00\x00II*\x00")
	if order.String() == "BigEndian" {
		b = []byte("Exif\x00\x00MM\x00*")
	}
	b = order.AppendUint32(b, 8)
	b = order.AppendUint16(b, 2)
	b = append(order.AppendUint32(order.AppendUint16(order.AppendUint16(b, 0x0110), 2), 4), "fon\x00"...)
	b = order.AppendUint32(order.AppendUint16(order.AppendUint16(b, 0x0112), 3), 1)
	b = order.AppendUint16(order.AppendUint16(b, orientation), 0)
	return part(0xe1, string(b)+"GPS s3cret")
}

func TestNothingButPixelsIsKept(t *testing.T) {
	raw := with(made(t, 600, 400), exif(binary.LittleEndian, 1), part(0xe1, "http://ns.adobe.com/xap/1.0/\x00s3cret"),
		part(0xe2, "ICC_PROFILE\x00s3cret"), part(0xed, "s3cret"), part(0xfe, "s3cret"))
	raw = append(raw, "s3cret after the end"...)
	p, err := newPicture(raw)
	if err != nil {
		t.Fatal(err)
	}
	for name, one := range map[string][]byte{"full": p.full, "small": p.small} {
		if bytes.Contains(one, []byte("s3cret")) || bytes.Contains(one, []byte("Exif")) {
			t.Errorf("%s: something of the metadata is left", name)
		}
		for rest := one[2:]; rest[1] != 0xda; rest = rest[2+int(binary.BigEndian.Uint16(rest[2:])):] {
			if m := rest[1]; m >= 0xe0 && m <= 0xef || m == 0xfe {
				t.Errorf("%s has a part %x", name, m)
			}
		}
		if !bytes.HasSuffix(one, []byte{0xff, 0xd9}) {
			t.Errorf("%s doesn't end with its end", name)
		}
	}
}

func TestTheSmallCopy(t *testing.T) {
	for _, c := range []struct{ width, height, w, h int }{
		{2048, 1536, 400, 300}, {1000, 2000, 200, 400}, {401, 401, 400, 400}, {400, 300, 400, 300}, {17, 9, 17, 9}, {2048, 1, 400, 1}, {1, 1, 1, 1},
	} {
		p, err := newPicture(made(t, c.width, c.height))
		if err != nil {
			t.Errorf("%v: %v", c, err)
			continue
		}
		full, err1 := jpeg.Decode(bytes.NewReader(p.full))
		small, err2 := jpeg.Decode(bytes.NewReader(p.small))
		if err1 != nil || err2 != nil {
			t.Fatal(err1, err2)
		}
		if p.width != c.width || p.height != c.height || full.Bounds() != image.Rect(0, 0, c.width, c.height) || small.Bounds() != image.Rect(0, 0, c.w, c.h) {
			t.Errorf("%v: got %dx%d, %v and %v", c, p.width, p.height, full.Bounds(), small.Bounds())
		}
		if c.w < 100 {
			continue
		}
		// The same colours in the same places.
		for x, want := range map[int]color.RGBA{c.w / 8: {200, 30, 30, 255}, c.w * 7 / 8: {30, 30, 200, 255}} {
			r, g, b, _ := small.At(x, c.h/2).RGBA()
			for i, got := range []uint32{r >> 8, g >> 8, b >> 8} {
				if diff := int(got) - int([]uint8{want.R, want.G, want.B}[i]); diff < -8 || diff > 8 {
					t.Errorf("%v at %d: %d %d %d, want %v", c, x, r>>8, g>>8, b>>8, want)
					break
				}
			}
		}
	}
	grey := image.NewGray(image.Rect(0, 0, 800, 800))
	for i := range grey.Pix {
		grey.Pix[i] = 90
	}
	p, err := newPicture(encoded(t, grey))
	if err != nil {
		t.Fatal(err)
	}
	if small, _ := jpeg.Decode(bytes.NewReader(p.small)); small.Bounds().Dx() != 400 || small.(*image.Gray).GrayAt(200, 200).Y != 90 {
		t.Errorf("grey: %v", small.Bounds())
	}
}

func TestRefusedPictures(t *testing.T) {
	good := made(t, 64, 48)
	size := bytes.Index(good, []byte{0xff, 0xc0})
	// claiming changes what the picture says about its size, not the picture: a huge one in a small file.
	claiming := func(width, height uint16) []byte {
		b := bytes.Clone(good)
		binary.BigEndian.PutUint16(b[size+5:], height)
		binary.BigEndian.PutUint16(b[size+7:], width)
		return b
	}
	progressive := bytes.Clone(good)
	progressive[size+1] = 0xc2
	for name, c := range map[string]struct {
		raw  []byte
		want string
	}{
		"nothing":               {nil, "isn't a JPEG"},
		"text":                  {[]byte("a photo, honestly"), "isn't a JPEG"},
		"PNG":                   {[]byte("\x89PNG\r\n\x1a\n0000000000"), "isn't a JPEG"},
		"only the beginning":    {good[:3], "isn't a JPEG"},
		"cut off in the parts":  {good[:size+4], "isn't a JPEG"},
		"cut off in the middle": {good[:len(good)-10], "damaged"},
		"no pixels":             {append(bytes.Clone(good[:size]), 0xff, 0xd9, 0, 0), "isn't a JPEG"},
		"pixels, no size":       {with(good, []byte{0xff, 0xda, 0, 2}), "isn't a JPEG"},
		"two sizes":             {with(good, good[size:size+2+int(good[size+3])]), "damaged"},
		"2049 wide":             {claiming(2049, 48), "larger than 2048"},
		"2049 high":             {claiming(64, 2049), "larger than 2048"},
		"huge":                  {claiming(65535, 65535), "larger than 2048"},
		"no width":              {claiming(0, 48), "isn't a JPEG"},
		"progressive":           {progressive, "Only baseline"},
		"on its side":           {with(good, exif(binary.LittleEndian, 6)), "stored upright"},
		"on its side, Motorola": {with(good, exif(binary.BigEndian, 8)), "stored upright"},
		"mirrored":              {with(good, exif(binary.BigEndian, 2)), "stored upright"},
		"RGB":                   {with(good, part(0xee, "Adobe\x00\x64\x00\x00\x00\x00\x00")), "colours"},
	} {
		_, err := newPicture(c.raw)
		if refused, ok := errors.AsType[Refused](err); !ok || !strings.Contains(string(refused), c.want) {
			t.Errorf("%s: got %v, want %q", name, err, c.want)
		}
	}
	for name, raw := range map[string][]byte{
		"upright": with(good, exif(binary.LittleEndian, 1)), "upright, Motorola": with(good, exif(binary.BigEndian, 1)),
		"no such way up": with(good, exif(binary.LittleEndian, 9)), "odd Exif": with(good, part(0xe1, "Exif\x00\x00II*\x00\xff\xff\xff\xff")),
		"short Exif": with(good, part(0xe1, "Exif\x00\x00MM\x00*")), "filling": with(good, []byte{0xff, 0xff, 0xff}),
	} {
		if _, err := newPicture(raw); err != nil {
			t.Errorf("%s: %v", name, err)
		}
	}
}

// Whatever is sent, it is stored or refused; it never brings the program down.
func TestDamagedPicturesNeverPanic(t *testing.T) {
	good := with(made(t, 40, 30), exif(binary.BigEndian, 1))
	random := rand.New(rand.NewPCG(1, 2))
	for range 3000 {
		raw := bytes.Clone(good)
		for range 1 + random.IntN(4) {
			raw[random.IntN(len(raw))] = byte(random.Uint32())
		}
		if _, err := newPicture(raw[:len(raw)-random.IntN(20)]); err != nil {
			if _, ok := errors.AsType[Refused](err); !ok {
				t.Fatalf("%T %v", err, err)
			}
		}
	}
}

var (
	home  = pgtype.UUID{Bytes: [16]byte{0xaa}, Valid: true}
	photo = pgtype.UUID{Bytes: [16]byte{0xbb}, Valid: true}
)

const (
	homeName  = "aa000000-0000-0000-0000-000000000000"
	photoName = "bb000000-0000-0000-0000-000000000000"
)

func newStore(t *testing.T) *Store {
	s := New(t.TempDir())
	s.Free = func() (uint64, error) { return MinFree, nil }
	return s
}

func files(t *testing.T, s *Store) (names string) {
	t.Helper()
	err := filepath.WalkDir(s.dir, func(path string, d fs.DirEntry, err error) error {
		if err == nil && !d.IsDir() {
			names += strings.TrimPrefix(path, s.dir+"/") + " "
		}
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	return strings.TrimSpace(names)
}

func TestSaveAndOpen(t *testing.T) {
	s := newStore(t)
	if s.Has(home, photo) {
		t.Error("there before it was saved")
	}
	if _, err := s.Open(home, photo, false); !errors.Is(err, fs.ErrNotExist) {
		t.Errorf("open: %v", err)
	}
	for range 2 {
		got, err := s.Save(t.Context(), home, photo, made(t, 800, 600))
		if err != nil || got.Width != 800 || got.Height != 600 || !s.Has(home, photo) {
			t.Fatal(got, err)
		}
		if got := files(t, s); got != homeName+"/"+photoName+".jpg "+homeName+"/"+photoName+".small.jpg" {
			t.Errorf("files: %s", got)
		}
	}
	for small, width := range map[bool]int{false: 800, true: 400} {
		f, err := s.Open(home, photo, small)
		if err != nil {
			t.Fatal(err)
		}
		if c, err := jpeg.DecodeConfig(f); err != nil || c.Width != width {
			t.Errorf("small %v: %v %v", small, c.Width, err)
		}
		f.Close()
	}
	os.Remove(filepath.Join(s.dir, homeName, photoName+".small.jpg"))
	if s.Has(home, photo) {
		t.Error("complete without its small copy")
	}
}

func TestARefusedPictureLeavesNoFile(t *testing.T) {
	s := newStore(t)
	if _, err := s.Save(t.Context(), home, photo, []byte("x")); err == nil {
		t.Error("saved")
	}
	s.Free = func() (uint64, error) { return MinFree - 1, nil }
	if _, err := s.Save(t.Context(), home, photo, made(t, 8, 8)); !errors.Is(err, ErrNoSpace) {
		t.Errorf("disk nearly full: %v", err)
	}
	s.Free = func() (uint64, error) { return 0, syscall.EIO }
	if _, err := s.Save(t.Context(), home, photo, made(t, 8, 8)); !errors.Is(err, syscall.EIO) {
		t.Errorf("not known how full: %v", err)
	}
	if got := files(t, s); got != "" {
		t.Errorf("files: %s", got)
	}
}

// Where the full picture is, there are both. So a save that fails halfway must not leave that one alone.
func TestTheFullPictureComesLast(t *testing.T) {
	s := newStore(t)
	full := filepath.Join(s.dir, homeName, photoName+".jpg")
	if err := os.MkdirAll(filepath.Join(full, "in the way"), 0o700); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Save(t.Context(), home, photo, made(t, 8, 8)); err == nil {
		t.Fatal("saved")
	}
	if got := files(t, s); got != homeName+"/"+photoName+".small.jpg" {
		t.Errorf("files: %s", got)
	}
}

func TestOneIsDecodedAtATime(t *testing.T) {
	s := newStore(t)
	s.turn <- struct{}{} // someone else's
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan error, 1)
	go func() { _, err := s.Save(ctx, home, photo, made(t, 8, 8)); done <- err }()
	cancel()
	if err := <-done; !errors.Is(err, context.Canceled) {
		t.Errorf("it didn't wait: %v", err)
	}
	<-s.turn
	if _, err := s.Save(t.Context(), home, photo, made(t, 8, 8)); err != nil {
		t.Error(err)
	}
	if _, err := s.Save(t.Context(), home, photo, nil); err == nil || len(s.turn) != 0 {
		t.Errorf("a refused one keeps the turn: %v", err)
	}

	// The turn lasts as long as the decoding, not only until it begins.
	raw := made(t, MaxSide, MaxSide)
	s.turn <- struct{}{}
	returned := make(chan time.Time, 1)
	go func() { s.decode(t.Context(), raw); returned <- time.Now() }()
	time.Sleep(200 * time.Millisecond) // until it waits
	<-s.turn
	start := time.Now()
	s.turn <- struct{}{}
	next, end := time.Now(), <-returned
	if end.Sub(next) > end.Sub(start)/2 {
		t.Errorf("the next one began %v before the end of %v", end.Sub(next), end.Sub(start))
	}
}

func TestOnlySoManyArriveAtOnce(t *testing.T) {
	s := newStore(t)
	var leave func()
	for range atOnce {
		var ok bool
		if leave, ok = s.Arrive(); !ok {
			t.Fatal("refused too early")
		}
	}
	if _, ok := s.Arrive(); ok {
		t.Error("one too many")
	}
	leave()
	if _, ok := s.Arrive(); !ok {
		t.Error("its place isn't free again")
	}
}

func TestTheRealDisk(t *testing.T) {
	if free, err := New(t.TempDir()).Free(); err != nil || free == 0 {
		t.Errorf("%d %v", free, err)
	}
	if _, err := New(filepath.Join(t.TempDir(), "missing")).Free(); err == nil {
		t.Error("no error for a folder that isn't there")
	}
}

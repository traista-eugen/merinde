package photos

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/jpeg"
)

const (
	// MaxBytes and MaxSide are what the phone keeps to: it scales a photo down before sending it.
	MaxBytes = 4 << 20
	MaxSide  = 2048
	// smallSide is the longer side of the copy for lists.
	smallSide = 400
)

// Refused says why a picture can't be used, for whoever reads the answer. Sending it again doesn't help.
type Refused string

func (r Refused) Error() string { return "photos: " + string(r) }

// ErrTooLarge is a picture with more than MaxSide pixels on a side.
const ErrTooLarge = Refused("The picture is larger than 2048 pixels.")

// picture is a photo written anew, so it has nothing but pixels: no place, time or phone, and nothing hidden after
// its end.
type picture struct {
	full, small   []byte
	width, height int
}

func newPicture(raw []byte) (*picture, error) {
	if err := check(raw); err != nil {
		return nil, err
	}
	decoded, err := jpeg.Decode(bytes.NewReader(raw))
	if err != nil {
		// Never the decoder's own error: "unexpected EOF" would look like a lost connection.
		return nil, Refused("The picture is damaged.")
	}
	small := shrink(decoded)
	if small == nil {
		return nil, Refused("The picture's colours can't be read. Send it in sRGB.")
	}
	p := &picture{width: decoded.Bounds().Dx(), height: decoded.Bounds().Dy()}
	if p.full, err = encode(decoded, 85); err != nil {
		return nil, err
	}
	p.small, err = encode(small, 80)
	return p, err
}

func encode(m image.Image, quality int) ([]byte, error) {
	var b bytes.Buffer
	err := jpeg.Encode(&b, m, &jpeg.Options{Quality: quality})
	return b.Bytes(), err
}

// check reads what stands before the pixels, and refuses what would take too much memory or time to decode, or would
// lie on its side once its metadata is gone.
func check(raw []byte) error {
	notOne := Refused("This isn't a JPEG.")
	if len(raw) < 4 || raw[0] != 0xff || raw[1] != 0xd8 {
		return notOne
	}
	sized := false
	for rest := raw[2:]; ; {
		for len(rest) > 1 && rest[0] == 0xff && rest[1] == 0xff { // filling
			rest = rest[1:]
		}
		if len(rest) < 4 || rest[0] != 0xff {
			return notOne
		}
		marker, length := rest[1], int(binary.BigEndian.Uint16(rest[2:]))
		if length < 2 || len(rest) < 2+length {
			return notOne
		}
		part := rest[4 : 2+length]
		rest = rest[2+length:]
		switch marker {
		case 0xc0, 0xc1: // the size, of a picture stored in one go
			if len(part) < 6 {
				return notOne
			}
			height, width := binary.BigEndian.Uint16(part[1:]), binary.BigEndian.Uint16(part[3:])
			if width == 0 || height == 0 {
				return notOne
			}
			if width > MaxSide || height > MaxSide {
				return ErrTooLarge
			}
			sized = true
		case 0xc2, 0xc3, 0xc5, 0xc6, 0xc7, 0xc9, 0xca, 0xcb, 0xcd, 0xce, 0xcf:
			// One in many passes takes four times the memory, and a small file can ask for so many of them that it
			// takes minutes. No phone sends that by itself.
			return Refused("Only baseline JPEG, not progressive or another kind.")
		case 0xe1:
			if exif, ok := bytes.CutPrefix(part, []byte("Exif\x00\x00")); ok && turned(exif) {
				return Refused("The picture must be stored upright, not turned by its metadata.")
			}
		case 0xda: // the pixels
			if !sized {
				return notOne
			}
			return nil
		}
	}
}

// turned: whether Exif says that the picture must be turned or mirrored to be looked at.
func turned(exif []byte) bool {
	var order binary.ByteOrder = binary.LittleEndian
	if bytes.HasPrefix(exif, []byte("MM\x00*")) {
		order = binary.BigEndian
	} else if !bytes.HasPrefix(exif, []byte("II*\x00")) {
		return false
	}
	if len(exif) < 8 {
		return false
	}
	at := int64(order.Uint32(exif[4:]))
	if at+2 > int64(len(exif)) {
		return false
	}
	entries := exif[at+2:]
	for range order.Uint16(exif[at:]) {
		if len(entries) < 12 {
			return false
		}
		if order.Uint16(entries) == 0x0112 {
			orientation := order.Uint16(entries[8:])
			return orientation >= 2 && orientation <= 8
		}
		entries = entries[12:]
	}
	return false
}

// shrink makes the copy for lists; nil for colours a phone doesn't send. It works on brightness and colour as they
// are stored, so nothing is converted.
func shrink(from image.Image) image.Image {
	width, height := from.Bounds().Dx(), from.Bounds().Dy()
	w, h := width, height
	if longer := max(w, h); longer > smallSide {
		w, h = max(1, w*smallSide/longer), max(1, h*smallSide/longer)
	}
	size := image.Rect(0, 0, w, h)
	switch m := from.(type) {
	case *image.Gray:
		to := image.NewGray(size)
		average(to.Pix, to.Stride, w, h, m.Pix, m.Stride, width, height)
		return to
	case *image.YCbCr:
		to := image.NewYCbCr(size, image.YCbCrSubsampleRatio444)
		average(to.Y, to.YStride, w, h, m.Y, m.YStride, width, height)
		// The colours are often stored in half the size.
		cw, ch := m.COffset(width-1, 0)+1, m.COffset(0, height-1)/m.CStride+1
		average(to.Cb, to.CStride, w, h, m.Cb, m.CStride, cw, ch)
		average(to.Cr, to.CStride, w, h, m.Cr, m.CStride, cw, ch)
		return to
	}
	return nil
}

// average gives each pixel of dst the mean of those of src that lie under it.
func average(dst []byte, dstStride, w, h int, src []byte, srcStride, width, height int) {
	for y := range h {
		top, bottom := y*height/h, (y+1)*height/h
		bottom = max(bottom, top+1)
		for x := range w {
			left, right := x*width/w, (x+1)*width/w
			right = max(right, left+1)
			sum := 0
			for row := top; row < bottom; row++ {
				for _, v := range src[row*srcStride+left : row*srcStride+right] {
					sum += int(v)
				}
			}
			n := (bottom - top) * (right - left)
			dst[y*dstStride+x] = byte((sum + n/2) / n)
		}
	}
}

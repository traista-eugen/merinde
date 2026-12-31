# Logo and app icon

_Chosen by the user 2026-12-31. It replaces "Steam m" (28 Oct), the flat bowl whose steam drew an m._

**The pot:** a paprika pot of soup on a small stove, the lid lifted, steam and a wooden spoon. The user generated the picture with an AI image tool; we cut it into layers and drew the steam again.

![The icon on a simulated iPhone: default, clear, clear dark, dark, tinted](brand/on-iphone.jpg)

## Files

| File | Use |
|------|-----|
| [`AppIcon.icon`](../../ios/Merinde/AppIcon.icon) | The app icon, for Icon Composer: background and three layers of 1024 px |
| [brand/mark.png](brand/mark.png) | The pot without a background, for lockups and in-app use |
| [brand/pot-original.webp](brand/pot-original.webp) | The picture as the user gave it |

## App icon

- **One file for every look:** iOS draws default, dark, clear (the see-through one) and tinted from the same layers. Before iOS 26 it shows a flat picture that Xcode makes from it.
- **Layers, from the front:** lid, steam (translucent), pot with stove and spoon. Each casts its own shadow, so the lid floats a little.
- **Background:** default from `#FFF4E1` to `#F7D6A6`, dark from `#34271F` to `#17110D`. In clear and tinted the system replaces it.
- **To change it,** open `AppIcon.icon` in Icon Composer (comes with Xcode). `ictool`, inside that app, draws any look from the command line, without a wallpaper behind it; for the real clear look put it on a simulator's Home Screen.

## Lockups

| Lockup | Where |
|--------|-------|
| Horizontal: mark + "Merinde" | Welcome screen, demo video, README |
| Stacked: mark above the wordmark | Splash, App Store art |

- Wordmark: "Merinde" in New York Bold (`.largeTitle.bold()` + `.fontDesign(.serif)`), never translated.
- Gap between mark and wordmark: ¼ of the mark's height. Clear space around the lockup: ½ the mark's height. Smallest mark: 28 pt; below that it's only a red spot.
- Don't outline, rotate or recolour the mark.

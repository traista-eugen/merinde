# Logo and app icon

_Chosen by the user 2026-12-31. It replaces the pot of soup (earlier that day) and "Steam m" (28 Oct)._

**The basket:** a woven basket with a red and cream rim, full of food: avocado, spinach, salmon, tomato, lemon. Merinde is the food packed for the road, and this is what it's carried in. The user gave the picture; we cut it into layers.

![The icon on a simulated iPhone: default, clear, clear dark, dark, tinted](brand/on-iphone.jpg)

## Files

| File | Use |
|------|-----|
| [`AppIcon.icon`](../../ios/Merinde/AppIcon.icon) | The app icon, for Icon Composer: background and four layers of 1024 px |
| [brand/mark.png](brand/mark.png) | The basket without a background, for lockups and in-app use |
| [brand/basket-original.webp](brand/basket-original.webp) | The picture as the user gave it |

## App icon

- **One file for every look:** iOS draws default, dark, clear (the see-through one) and tinted from the same layers. Before iOS 26 it shows a flat picture that Xcode makes from it.
- **Layers, from the front:** handle and rim; tomato and lemon; the other food; the whole basket. The last one is the whole picture, so no gap shows between the others.
- **Background:** default from `#93A552` to `#667A33`, dark from `#2A3318` to `#12170A`. In clear and tinted the system replaces it.
- **To change it,** open `AppIcon.icon` in Icon Composer (comes with Xcode). `ictool`, inside that app, draws any look from the command line, without a wallpaper behind it; for the real clear look put it on a simulator's Home Screen.

## Lockups

| Lockup | Where |
|--------|-------|
| Horizontal: mark + "Merinde" | Welcome screen, demo video, README |
| Stacked: mark above the wordmark | Splash, App Store art |

- Wordmark: "Merinde" in New York Bold (`.largeTitle.bold()` + `.fontDesign(.serif)`), never translated.
- Gap between mark and wordmark: ¼ of the mark's height. Clear space around the lockup: ½ the mark's height. Smallest mark: 28 pt; below that the food can't be made out.
- Don't outline, rotate or recolour the mark.

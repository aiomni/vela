# Guide screenshots

The menu screenshots were captured on 2026-12-10 using the actual AppKit companion and menus in an isolated documentation preview. The toolbar screenshot was refreshed on 2026-12-12 by rendering the native companion view offscreen with private preferences. The English and Simplified Chinese toolbar renders matched. The glass background can vary on a live desktop.

- `companion-toolbar.png`: companion enlarged for readability, toolbar below it; manual keep-awake and Agent watch are off.
- `companion-menu.en.png` and `companion-menu.zh-CN.png`: companion context menu.
- `menu-bar.en.png` and `menu-bar.zh-CN.png`: main menu in the idle state. The unavailable blackout action appears gray in this preview.

The preview used private preferences and remote files, disabled automatic update checks and global shortcuts, and supplied no running remote host. It did not enable keep-awake, disconnect displays, or change the installed app. Screenshots include only the preview UI against a plain background; no personal desktop content is included. The temporary capture entry point was removed after export. Temporary build files and intermediate images are kept outside tracked source under `.build/documentation-backup/`.

When updating these images, capture the native UI in both languages, keep the button order and menu text consistent with the guide, and inspect each image for clipping and unrelated desktop content. Do not redraw the companion or replace native menus with mockups.

The guide's structure was informed by [Maccy's Usage section](https://github.com/p0deje/Maccy#usage) and the [Rectangle Pro illustrated guide](https://rectangleapp.com/pro/docs/custom-size-position/): show the entry point, explain the action beside its screenshot, and keep advanced details separate. No third-party text or screenshots were copied.

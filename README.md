<p align="center">
  <img src="Assets/Backdrop.png" width="128" alt="Backdrop app icon">
</p>

<h1 align="center">Backdrop</h1>

<p align="center">A simple Mac app for setting your own live wallpapers on your desktop and lock screen.</p>

<p align="center">
  <a href="https://github.com/notsonata/Backdrop/releases/latest"><strong>Download the latest version</strong></a>
</p>

<p align="center">
  <img src="Assets/Screenshots/library.png" width="760" alt="The Backdrop library, with one video set for the desktop and another for the lock screen">
</p>

## What it does

- **Moving wallpapers** on your desktop, your lock screen, or both. Each can have a different video.
- **Your own videos.** Add any MP4, MOV or M4V file your Mac can play.
- **Saves battery.** The desktop video can pause on battery, when the battery is low, in Low Power Mode, or when windows cover the desktop.
- **Stays out of the way.** It opens at login, makes no sound, and you can hide its menu bar icon.
- **Private.** Backdrop has no account, no ads and no tracking, and it never goes online.

## What you need

- A Mac with Apple silicon (M1 or later)
- macOS 27. Backdrop was made and tested on macOS 27.2. It also opens on macOS 26, but that hasn't been tested.

## Install

1. [Download Backdrop](https://github.com/notsonata/Backdrop/releases/latest) and double-click the zip file to unpack it.
2. Drag **Backdrop** into your **Applications** folder.
3. Open it. The first time, macOS will say it can't check the app, because Backdrop isn't registered with Apple.
4. Click **Done**, then go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

You only need to do this once.

## Set a wallpaper

1. Click **Add Videos…**, or drag videos into the window.
2. Under a video, click **Desktop** or **Lock Screen**. To use it for both, click **…** and choose **Use for Both**.

The first time you use a video on the lock screen, Backdrop has to convert it. This can take a couple of minutes. After that, switching is quick.

To see your lock screen, press **Control + Command + Q** and wait a few seconds for the video to get going.

## Settings

Click the gear to change how Backdrop behaves.

<p align="center">
  <img src="Assets/Screenshots/settings.png" width="760" alt="Backdrop settings for startup, video scaling and when to pause">
</p>

The pause options only affect the desktop. macOS plays the lock screen video itself.

## Questions

**Why does my desktop show my lock screen picture?**
Backdrop isn't running. macOS has one wallpaper for both screens, and Backdrop plays your desktop video on top of it. Open Backdrop again and your desktop video comes back.

**My lock screen isn't moving.**
Give it a few seconds, because the video starts slowly. If it still doesn't move, click **Lock Screen** under the video again. If you use another wallpaper app, quit it first.

**It stopped working after a macOS update.**
Apple doesn't offer an official way to put your own video on the lock screen, so an update can break it. Check here for a newer version of Backdrop.

**Where did the menu bar icon go?**
You can hide it in Settings. Open Backdrop from your Applications folder to get its window back.

**Does it move or change my videos?**
No. Backdrop makes its own copies and leaves your originals alone. The copies take up space, especially for the lock screen. Remove a video from Backdrop to delete its copies.

## Uninstall

1. In Backdrop's settings, click **Restore macOS Lock Screen** and turn off **Keep running and open at login**.
2. Press **Command + Q** to quit, then drag Backdrop from Applications to the Trash.
3. To delete its copies of your videos too, open Finder, press **Command + Shift + G**, go to `~/Library/Application Support` and delete the **Backdrop** folder.

## Help

Found a problem? [Open an issue](https://github.com/notsonata/Backdrop/issues) and say which macOS version you have and what happened.

## Thanks

The lock screen feature builds on what [Loomwall](https://github.com/vasuag09/Loomwall) and [Mayfly's Wallpaper Lab](https://github.com/MysticalMayfly/mayflys-wallpaper-lab) worked out. Backdrop isn't affiliated with Apple.

## License

Copyright © 2026 notsonata. Backdrop is free and open source under the [GNU General Public License v3.0](LICENSE). You can use, change and share it, but if you share your own version, you must share its source code under the same license.

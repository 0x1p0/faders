
### First launch
Faders isn't notarized by Apple yet, so macOS may say it can't verify the app. Either open **System Settings → Privacy & Security** and click **Open Anyway**, or run this in Terminal after dragging Faders into Applications:

```bash
xattr -dr com.apple.quarantine /Applications/Faders.app
```

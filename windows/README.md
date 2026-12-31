# SpellCheck for Windows

The same tool as the Mac app, written in C# (WPF, .NET 10). The Mac app's Swift code is not used here, except for its emoji list.

## Use

1. Download `SpellCheck.exe` from the newest `windows-v…` [release](https://github.com/lyngvaldarnegard/SpellCheck/releases) and start it. It lives in the tray, next to the clock. Windows may warn that the app is not signed: choose **More info**, then **Run anyway**.
2. Add an API key in Settings, press **Fetch models** and tick the models you accept. **Import from Mac…** reads the Mac app's `~/Library/Application Support/SpellCheck/settings.json`.
3. Select text in any app, press **Alt+L** and pick a prompt.

Settings are stored in `%APPDATA%\SpellCheck`. API keys are encrypted with Windows' own data protection (DPAPI).

## How text is replaced

Windows has no single way to read text from every app, so SpellCheck uses the app's own copy and paste. Before pasting it copies the selection once more. If the text is no longer the same, or another field is active, nothing is pasted and the result is left on the clipboard.

Limits:

- Apps running as administrator can only be used if SpellCheck runs as administrator too.
- In a terminal the result is put on the clipboard instead of being pasted.
- Mac symbol icons (SF Symbols) do not exist on Windows and are shown as a check mark. Emoji icons work, in one colour.

## Layout

| Path | Contents |
|------|----------|
| `Core/` | API calls, model ranking, prompts and settings. Runs on any OS. |
| `App/` | The Windows app: shortcut, prompt list, copy and paste, Settings, Prompt Editor, tray icon. |
| `Tests/` | Unit tests, including a check that prompts and addresses match the Mac app. |
| `E2E/` | Drives the finished `.exe` with real key presses in real windows. |

## Build, test and release

```sh
dotnet test windows/Tests
dotnet publish windows/App -c Release -o windows/publish
```

To release, raise `<Version>` in `Directory.Build.props`, add `release-notes/<version>.md` and merge to `main`. The workflow tests the app and publishes `windows-v<version>`.

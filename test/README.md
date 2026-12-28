# Utilix Test Build

An isolated copy of Utilix for testing new features **without the permission
onboarding loop** of the installed app.

## Why the installed app keeps asking for permissions

macOS grants Full Disk Access, Accessibility, and Screen Recording to an app's
**code signature**, not to its name. A fresh build has a new signature, so
macOS treats it as a brand-new app and asks again. The installed app also
force-restarts itself after you grant Full Disk Access, which is annoying when
you are iterating.

## How the test build fixes it

1. **No onboarding loop.** The test bundle carries a `UtilixTestBuild` flag.
   When set, the app skips the Full Disk Access gate and the Accessibility
   prompts completely. It just opens, every time.
2. **Permissions granted once, forever.** `run_test.sh` signs every test build
   with one stable self-signed identity (`Utilix Test Development`, created on
   first run and stored in your login keychain). Because the signature never
   changes, the first time you grant permissions in System Settings they stay
   granted for every later build of the test app.
3. **Same data as the real Utilix.** The test app shares your real data:
   - `~/Library/Application Support/Utilix/` (clipboard history, snippets,
     QR codes, temp notes, settings, chat sessions)
   - The encrypted local secrets database (AI provider keys)
   - The running installed Utilix is never killed by the script. Only the test
     copy (`UtilixTest` process) is stopped and restarted.

## Usage

```bash
./test/run_test.sh              # build + sign + open the test app
./test/run_test.sh --no-launch  # build + sign only
./test/run_test.sh --adhoc      # build + sign ad-hoc (may re-prompt per build)
```

First run may ask you to unlock your login keychain while the signing identity
is created. After the app opens, the very first time you use a permission-gated
feature (automation, file access, screen capture) macOS may ask **once**; grant
it to `Utilix Test` and it will not ask again on later builds.

The built app lives in `TestBuild/Utilix-Test.app` (git-ignored). Stop it with:

```bash
pkill -x UtilixTest
```

## Notes

- Only one test copy runs at a time; `run_test.sh` restarts it automatically.
- If the main Utilix is also running, both share the same data files. For
  accurate testing of file-based state, quit the main Utilix first
  (right-click its menu bar icon → Quit).
- The test app uses bundle id `com.utilix.menubar.test`, so it never shadows
  the installed `com.utilix.menubar` in Launch Services or the Dock.

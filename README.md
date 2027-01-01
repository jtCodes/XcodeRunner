# XcodeRunner

![XcodeRunner showing an app running on an iPad, with CPU and memory usage, build progress, and live console logs](docs/xcoderunner.png)

**Review AI-generated changes. Test on your device. Keep Xcode closed.**

A lightweight native Mac companion for developers working with Codex, Cursor, VS Code, or another editor. Follow the code changes your AI tool makes, decide when to build, and validate the results on an iPhone, iPad, or simulator.

## Is it for you?

Try XcodeRunner if your project already builds in Xcode and you want to stay in control of AI-driven development without keeping the full IDE running. Keep more headroom for your editor and AI tools while reviewing changes and manually testing your app.

Run your app once in Xcode to check dependencies and signing before importing it. XcodeRunner uses your installed Xcode toolchain and existing project settings.

## Why use XcodeRunner?

- **Reduce IDE overhead:** keep Xcode’s editor and debugger closed during routine development, avoiding their ongoing memory use and background work.
- **Review what the AI changed:** inspect live Git diffs, staged/unstaged changes, line counts, edit times, and the current branch.
- **Work with Git.** Switch branches, stage files, commit changes, browse history, and sync with your remote.
- **Validate on your terms:** choose a device and press **⌘R** to build, install, and launch. File changes never trigger builds automatically.
- **Check the results:** follow build progress and live app logs, with clickable warnings and errors.
- **Manage multiple projects:** import a folder, queue runs, and use menu-bar controls for quick access.
- **Prepare a release:** update version/build numbers, upload to TestFlight, or open an archive in Xcode Organizer.

## Resource use

While an app is running, CPU usage and memory footprint appear beside **Running**. Simulator readings are automatic. For an iPhone or iPad, choose **Device Stats (Debug)** in the scheme menu, select **Debug**, then press **⌘R**. This links a small reporter into the device build without editing the project. Turn it off and rebuild to remove the reporter. Release builds and archives are unaffected.

In one development-session snapshot on November 16, 2026:

| Running software | Physical memory footprint |
|---|---:|
| Xcode 27 and related helpers | **~3.4 GiB** |
| XcodeRunner  | **55 MiB** |

Measured with macOS `vmmap`; Xcode’s debugger alone accounted for ~2.8 GiB. This is an example, **not a matched-workload benchmark or guaranteed saving**. Build tools and simulators still need CPU and RAM. CPU savings have not yet been benchmarked. [Measurement details](docs/APP_DESIGN.md#memory-measurement).

## Requirements

- macOS 14 or later, with full Xcode installed and its first-launch setup completed.
- An iOS/iPadOS project with a runnable app scheme and working signing configuration.
- For physical devices: pairing/trust completed and Developer Mode enabled.

## Give it a try

1. Download the `.dmg` from [GitHub Releases](https://github.com/jtCodes/XcodeRunner/releases), open it, and copy **XcodeRunner** to **Applications**.
2. Open XcodeRunner and use **+** in the sidebar to add a project, workspace, or folder.
3. Select an app scheme and destination, then press **Run** or **⌘R**.

To build from source, open `XcodeRunner.xcodeproj` in Xcode, choose the **XcodeRunner** scheme, **My Mac** and your signing team, then run.

Build, install, and launch jobs run one at a time. Additional runs are queued. Archiving opens Xcode for the Organizer handoff.

If scheme discovery fails, choose **Open in Xcode**, resolve any setup errors and run the app successfully. Return to XcodeRunner and choose **Refresh Schemes**.

## Work with Git

Click a file under **Changes** to review its diff. Check files to stage them, then click the floating **Commit** button above the console. Enter a summary and press **⌘Return** to commit. Use **History** to inspect earlier commits.

Choose a branch from the branch menu. If you have local edits, you can bring compatible changes along or stash them and restore them when you switch back.

**Fetch** checks the remote for updates. **Pull** fast-forwards a clean working tree. **Push** asks you to confirm the destination. Remote operations use your existing Git credentials.

## Upload to TestFlight

On your Mac, select a project and choose **Upload to TestFlight…** from the scheme menu or **Run** menu. Review the app ID, team, configuration and version. The default is Release and the account configured in Xcode. You can choose an App Store Connect team API key instead. **Save Settings** remembers the configuration and signing choice for this project without starting an upload. The private key stays in its original file on your Mac.

Click the version next to the pencil to open **Version & Build** for the upload configuration. Saving updates the project's files immediately and refreshes the preview. Cancelling the upload later leaves those edits in place.

**Archive & Upload** builds the current working files, checks the signed archive and uploads to App Store Connect using Xcode’s automatic build numbering. The uploaded number can differ from the local build. You can leave Xcode closed. The Mac needs Xcode installed, an app record in App Store Connect, and permission to sign and upload for that team.

To use the iPhone remote, share the project and enable **Allow TestFlight Uploads** in the Mac’s iPhone menu. This permission applies to paired devices for that project during the sharing session and requires **Allow Device Runs**. On the phone, tap the device icon, choose **Upload to TestFlight…** and confirm the preview. The Mac continues if you leave the companion.

The project screen shows packaging, analysis and transfer as Xcode reports them. **Waiting for Apple** means Xcode is awaiting a response to its package analysis. **Uploaded to App Store Connect** confirms the upload. Check [App Store Connect](https://appstoreconnect.apple.com/apps) for processing and tester availability. On failure, open the status row for the error report.

After an interruption, check App Store Connect before retrying. On the Mac, choose **Use saved archive** in the upload form to skip rebuilding when the last archive matches the scheme, bundle ID, team, version and build. This sends the archived build and excludes later edits. You can also use **Open Last Archive** to continue in Xcode Organizer.

## iPhone and iPad companion

The **XcodeRunnerMobile** scheme in the same project runs on iOS and iPadOS 17 or later. Build both apps from the same checkout. Keep your Mac awake with XcodeRunner running and connect both devices to the same local network.

1. On the Mac, click the **iPhone icon** beside the project name in the toolbar to share that project. The pairing window opens the first time. Use **File → iOS Companion** to manage multiple projects.
2. On your phone or iPad, scan the QR code once or paste the manual code. Allow local network access when prompted. Each code expires after five minutes or one use. Choose **Pair Another Device** on the Mac to generate a new one.
3. Open a project to review uncommitted files, staged and unstaged diffs, or recent history. Git write access is off by default. Use the arrow beside the iPhone icon to enable **Allow Git changes** for all shared projects.
4. To commit, tap the circles beside files or **Select All**. A filter limits selection to matching files. Tap **Commit** to review all staged files, including any hidden by the filter, and enter a summary. The commit stays on the Mac until you push from **Sync**.
5. To discard unstaged edits, swipe left or long-press a file in **Changes**. Use the undo arrow beside **Select All** to discard across the filtered list. Review the confirmation before continuing. Staged changes stay intact. Untracked files go to your Mac’s Trash. To discard a staged edit, unstage it first.

With Git changes enabled, you can also switch local branches, fetch, fast-forward pull, and push. Git runs on the Mac using its existing credentials.

### Run on an iPhone or iPad

Each time you share a project, paired companions can run it on physical iPhones and iPads available to your Mac. To turn this off for a project, open the arrow beside the iPhone icon and uncheck **Allow Device Runs**. Git write access is separate.

In the companion, tap **▶︎** in the project toolbar to build, install and launch immediately using the Mac’s scheme, configuration and current physical destination. Tap the device icon to choose a different destination or check progress. If there’s no eligible destination, **▶︎** opens the picker. Running on a chosen device updates the project’s Mac destination. Use **■** to remove a queued run, cancel a build or stop the running app. **Launch Again** appears when the Mac can reuse the installed build.

The project screen shows the current build step and the first error. Tap the status row for more details. **Copy for AI** copies the failing step, project, scheme, configuration, issue counts and up to 20 errors with file locations when available. Use the copy button beside an individual error to copy just that diagnostic. Review the text before sharing it. Copying puts it on your clipboard without contacting an AI service.

### Sharing and privacy

The companion remembers your Mac in Keychain and reconnects when you open the app. Each time you return, it asks the Mac to rescan the checkout for the current screen, including an open file diff. If the Mac is offline, the companion shows a warning and retries automatically.

Keep the code private. All paired devices can access the projects you share. Repository history and branch changes apply to the entire repository, even when the project is a subfolder.

Sharing continues when you close the windows or switch projects. Click the iPhone icon again to stop sharing that project. To stop everything, use **Stop Sharing** in the Mac menu bar or quit XcodeRunner. **Forget All Devices** in the companion window revokes every pairing. To remove the saved Mac on one phone or iPad, choose **Disconnect → Forget Mac**.

For detailed behavior, implementation notes, and contributor checks, see [App design and behavior](docs/APP_DESIGN.md).

# App design and behavior

Detailed workflow, implementation notes, and validation guidance for XcodeRunner. For a quick introduction and setup, see the [README](../README.md).

A native macOS dashboard for the Codex → Run → check your iPhone workflow. Xcode must be installed and configured, but its window can stay closed while XcodeRunner builds other apps.

## First run

1. Open `XcodeRunner.xcodeproj` in Xcode. Choose **My Mac** and your signing team, then run XcodeRunner once.
2. Click **Add Project** and choose a broad folder to recursively import all its Xcode projects, or select one `.xcworkspace` / `.xcodeproj`. When a scan finds multiple projects, a review popup lists the new projects with all checked. Uncheck any to exclude them, use Select All / Deselect All, then confirm Import; Cancel adds nothing. Folder import prefers workspaces over projects they actually reference, resolves nested workspace references, collapses equivalent workspaces, skips empty/broken workspaces, skips dependency/generated folders and symlinks, and preserves already saved projects and settings. Scheme discovery runs sequentially with progress shown in the sidebar. New projects prefer schemes backed by app targets or an app launch action, with the suggestion marked in the picker. Existing saved selections are preserved. If no runnable app scheme can be identified, choose one manually; dependency/library schemes are never selected just because they sort first. Re-import the folder later to pick up newly created projects.
3. Open the menu beside the version at the right of the toolbar to choose **Scheme** and **Configuration**, then a paired iPhone/iPad or iOS simulator in the top toolbar. The destination menu groups real devices above simulators, with available devices first. Opening the destination list automatically refreshes devices and simulators.
4. Press **Run** in the toolbar, **Run → Run Selected Project**, or **⌘R** to build, install, and launch. Other projects can be queued while one is running. Press **Stop** (⌘.) to cancel the selected project’s active operation, remove its queued run, or stop its attached app. Other projects continue.

The target is macOS-only, with a macOS 14 minimum. App Sandbox is disabled because the app needs to execute development tools and read project folders; Hardened Runtime is enabled.

## Behavior

- A background-free, monochrome version of the run/code emblem stays visible in the macOS menu bar and adapts to light/dark appearance. Small static corner badges reflect status: orange hammer for build/preparation, arrow for installation, lock for unlock wait, green play for a tracked running app, red exclamation for a failed run, green checkmark for a completed run, and gray stop for app exit/cancellation. Idle shows the unbadged emblem. Its tooltip identifies the current activity. It opens quick controls for saved projects, device selection, Run/Queue/Stop, Launch Again, and app status. Closing the main window keeps XcodeRunner and its console sessions alive. Open Window restores the full dashboard; Quit shuts down active commands and console forwarders. The menu and main window share the same project settings and build queue.

- Select sidebar projects with Command-click or Shift-click, then use **Remove**, the context menu, or Delete to remove one or several saved entries. Source files and folders stay on disk. Active/queued projects are kept until their runs finish or are cancelled/unqueued.
- The last selected project is restored when the app reopens, shared between the main window and menu bar. If it has been removed, the app selects a remaining project.
- Projects and their settings persist in `~/Library/Application Support/XcodeRunner/projects.json`. Per-project build caches live alongside it in `DerivedData`.
- **Git changes** and sidebar counts show staged, unstaged, untracked, renamed, deleted, and conflicted files under the project folder, using Git's ignore rules. Paths are relative to the repository root. Git changes are shown before the first run and remain until the repository's state changes; a successful build/run does not clear them. Folders outside a Git repository show a clear unavailable message.
- Filesystem events refresh read-only Git status, never builds. Both source files and Git metadata are watched (including external worktree Git directories), and returning to the app refreshes status. Refreshes no longer hash entire ignored dependency trees. The sidebar keeps a fixed count slot and stable alphabetical order.
- The run panel sits at the top of the main content and scrolls with Git changes. It reserves the timer, phase and action rows before a run starts so status changes keep the Git list in place. It shows the queue position or the current step in Prepare → Build → Install → Launch. Launch Again and Archive each show their single step. TestFlight shows Archive and Upload. The timer freezes when the operation finishes. A failure identifies the step and shows the first error. Select the output shortcut to reveal Build Output or, after a successful launch, App Console. Warning and error counts open filtered Issues.
- After a successful launch, the panel, sidebar and menu follow the matching console through **Running** and **Exited**. While the app is running, a faint green ring pulses around the play icon and toolbar dot unless Reduce Motion is enabled. A lost or detached connection shows **Console disconnected**. Completed steps and time to launch stay visible. Queued jobs, new operations and failures take precedence over a previous console.
- Build activity comes from Xcode’s text output. The count measures observed actions and cannot predict percent complete. After ten seconds of silence the panel shows time since the last output.
- The run panel and Git list share a background that extends behind the toolbar controls and follows the selected project. Slate indicates readiness or queueing, blue covers the build through launch, green indicates success, amber calls for attention, and red indicates failure. Stopping, exit, cancellation and disconnection return to the window background. Light mode uses softer colors. Increase Contrast removes the tint and Reduce Motion disables the fade. The sidebar, output and diff viewer keep their own backgrounds.
- The run panel links to output and issues. The new heading fades in as the symbol changes. Timer ticks and compiler output leave the heading in place.
- Each phase bar fills from the left when its step starts. A moving highlight indicates activity without estimating a percentage. Earlier steps use a muted accent until the run or archive succeeds, when all bars turn green together. Failed and locked steps use red and orange respectively. Reduce Motion disables the transitions and moving highlight.
- The version and project settings controls share one native toolbar background. On macOS 26 and later the toolbar supplies [Liquid Glass](https://developer.apple.com/design/human-interface-guidelines/materials).
- Builds are serialized across projects. Settings are locked for active or queued projects. Every queued run records its Git/source fingerprint when it actually starts.
- **Launch Again** reopens the last successfully run app on the same destination when settings and the latest Git/source fingerprint match the last successful run, even if that run included uncommitted files. **Run** always builds, even when no source changes are detected.
- **XcodeRunner** appears above the sidebar project list. The toolbar groups the Play and Stop icons together. Both stay visible when disabled. The destination and app status share one system toolbar background, separated by a divider. Long device names truncate on one line.
- The inline status follows the console for the selected scheme, configuration and destination. It shows green **App Running**, gray **App Exited**, amber **App Starting**, or gray **App Unknown** when disconnected or untracked. It tracks the attached process, including background execution, and does not query apps launched independently.
- **Issues** lists each run’s compiler warnings/errors and deployment failures, with All/Errors/Warnings filters. Warning/error totals open the corresponding filter; failures open Issues automatically. Click a file location for a read-only preview of the current file at its reported line, or choose Open in Xcode. Location-free messages remain copyable. The list resets on each Run/Launch Again and deduplicates repeated identical compiler diagnostics. Raw runtime console output is separate; the Issues list does not infer severity from arbitrary app log text.
- **Build** shows build and deployment logs. **Console** connects automatically during launch and streams app output without blocking the build queue. Both show a timestamp on the left of each message, using the source time when available and the local receipt time otherwise. Wrapped lines align under the message. Copy Visible includes the displayed times. Copy All Logs preserves the original log text.
- Physical-device consoles use `devicectl --console` with `OS_ACTIVITY_DT_MODE=enable`; simulators use `simctl launch --console-pty` with the equivalent child environment. Both run with a real terminal. Framework/SwiftUI messages depend on what the OS forwards; exact parity with Xcode is not guaranteed. This streams the launched app, not the entire device’s unified log, and does not attach a debugger.
- Console sessions have no lifetime timeout, retain a bounded tail, and are replaced when the same project/app is launched again. Launch must be confirmed within 45 seconds before the last successful run is recorded. Disconnect, project removal, and app quit stop local forwarders. Disconnect leaves the app alone. **Stop App** sends SIGTERM through the attached device or simulator console for the selected run settings. The console keeps receiving output while the app exits. If the app is still attached after five seconds, Stop becomes available again. Use Run/Launch Again to reconnect (which relaunches the app).
- Physical-device installation and launch check `devicectl device info lockState`. A confirmed lock shows **Unlock Device** in the toolbar with a countdown in run progress, waits up to two minutes, and automatically continues after unlock. A lock-related deployment failure also waits and retries within the same bounded window. Stop cancels the wait; timeouts preserve the last successful run fingerprint. Unknown initial lock status does not block deployment, but a previously confirmed lock requires an explicit unlocked result before continuing. Simulators bypass this check.
- Paired wireless devices can establish a connection on demand. “Paired · connects on run” is not a reachability guarantee; an offline device fails at installation/launch and leaves changes pending.

## Prerequisites and current scope

Accept Xcode’s license and finish its first-launch setup. XcodeRunner honors `DEVELOPER_DIR` and the selected full Xcode, falling back to `/Applications/Xcode.app` when standalone Command Line Tools are selected. This choice applies only to child processes. Configure the target app’s signing in Xcode and perform any initial pairing/trust steps. Physical devices need Developer Mode. XcodeRunner uses existing signing configuration; it does not automatically change profiles or pass `-allowProvisioningUpdates`.

This version supports local iOS/iPadOS app schemes with one runnable app target, plus iOS simulators. Workspaces without a configuration list fall back to Debug/Release. Remote SSH hosts, interactive debugging, custom configurations for those workspaces, and watch/tv/vision targets are outside the current scope. Archiving is supported as described below.

## Lightweight verification

Run `Scripts/check.sh` to typecheck the app source and run a small helper executable covering change snapshots, persistence, device-response parsing, product lookup, recursive folder import, streamed progress parsing, console launch acknowledgement/lifecycle, unlock wait/retry/timeout/cancellation, UTF-8 output, literal process arguments, and cancellation. It does not build the app or invoke a project build/install/launch. SwiftUI compiler macros require the compiler’s normal execution permissions.

Source checks do not establish visual acceptance or successful device deployment. Validate those by running XcodeRunner and deploying a known working app to your paired iPhone.

## Icon assets

The app icon is configured through `Assets.xcassets/AppIcon.appiconset` for Debug and Release. Menu bar artwork uses a native vector version of the code/play emblem with no background tile, with status badges composited into one image. Original artwork and its built-in image-generation prompt are in `DesignAssets`. `Scripts/PreviewMenuBarIcons.swift` renders the offscreen badge contact sheet when compiled alongside `MenuBarIconRenderer.swift`; this does not build the app.

## Version controls

The toolbar shows the project name above its folder path immediately after Play and Stop. Both lines truncate independently. Click the title to reveal the project in Finder. At the right end of the toolbar, the version button sits beside a menu labeled with the current scheme and configuration, such as **Reader (iOS) · Debug**. Each control highlights independently on hover. Click the menu to change either selection or access project actions. The menu stays on one line and truncates the scheme first. Hover for the full scheme and configuration, or hover over the project title for its full name and path.

Opening the version popover reads the current version and build from the selected scheme and configuration before enabling edits. The toolbar keeps its previous label during the refresh. Use Major, Minor, Patch or +1 to bump a value. Right-click for **Refresh Version** without opening the editor. An info icon on the button opens details when editing is unavailable.

**Save & Sync** updates each value at its source across the app’s configurations. An explicit target setting takes precedence. When a target inherits the version or build number, the editor updates the matching project configuration and leaves the inheritance in place. The edit sheet identifies shared settings because changes also apply to other targets that inherit them. Literal Info.plist values remain editable, including projects that mix plist and build settings.

Saving preserves project and XML plist formatting, keeps binary plists in their original format and refuses to overwrite files changed externally. Settings supplied only by xcconfig files, conditional values, unsupported expressions and mismatches with Xcode’s resolved values stay read-only. Reading versions queries build settings without building the app.

## Archiving

Choose **Archive & Open** from the scheme and configuration menu or the app’s Run menu (⇧⌘B). Before building, archiving synchronizes editable app version settings across the target’s configurations, including earlier bumps saved only to Debug. Archiving uses the selected scheme’s Archive configuration and a generic iOS device, independent of the Run configuration/device. Output, clickable diagnostics, progress, and Stop share the existing build pipeline. Completed app archives are saved under `~/Library/Developer/Xcode/Archives` and checked against the displayed app version/build before opening in Xcode for validation/distribution; **Open Last Archive in Xcode** retries opening the saved result. Archiving does not install, launch, upload, or change the Git list or last successful run fingerprint. Only one build/archive runs at a time; archive requires an idle queue.

## Running app statistics

The Running panel shows the latest CPU and physical memory footprint sample every two seconds. CPU is averaged over the interval, with 100% representing one fully occupied core. The footprint is in decimal MB. The display clears when the console disconnects or the app exits.

- Simulator runs use the app PID from the launch acknowledgement and macOS process counters. The console checks the start time to reject reused PIDs.
- On a physical device, enable **Device Stats (Debug)** in the scheme menu and run a **Debug** build. XcodeRunner compiles a small C reporter in its own DerivedData folder and passes it to the app linker for that build. The reporter starts only with the launch environment flag. Its samples travel over the existing console connection and are removed before logs are stored. Missing readings expire after six seconds.
- The toggle is stored per project. Changing it requires a new device build before Launch Again is available for that configuration. Disable it and run again to build without the reporter. The app's source, project settings, Release builds, and archives remain unchanged.

## Output panel

Build, Console, and Issues share one toolbar and retain separate scroll positions when switching tabs. Build and Console each keep their own filter and pause state until the next build or console session. Scrolling up leaves capture and display live while holding the reading position. Scrolling to the bottom follows new lines again. Only the Pause button freezes the displayed log. Resume catches up with the latest output.

Drag the top divider to resize the output area or double-click it to reset its height. Drag the divider down near the bottom and release to snap closed, or use the collapse icon on the far right of the output bar or **View → Expand Output** (⇧⌘Y). Collapse and expansion animate, respecting Reduce Motion. The bar and tabs always remain visible; use its right-hand control, choose a tab, or drag the divider upward to expand it. Height and expansion state are remembered, and tab switches retain the same height. Collapsing output leaves builds and live console capture running. Selecting diagnostics reveals the panel.

## Project icons and caching

Project rows show the selected app target’s icon from its configured app-icon asset catalog. Source artwork is downsampled off the UI thread and works before the first run. An existing built app supplies the icon when source artwork is unavailable; otherwise a neutral fallback is shown. Icon discovery shares the read-only build-settings reader used by the version editor and never builds the app.

Sidebar icons are cached in memory and on disk under `~/Library/Caches/XcodeRunner/ProjectIcons-v1`. Unchanged cached icons skip Xcode settings queries and asset scans after relaunch. Cache entries are separated by project, scheme, and configuration, and fingerprints detect changes to project/scheme files and source artwork. A stale thumbnail stays visible while refreshing, including when a project is temporarily unavailable. Build results, live device state, and Git changes continue to use live checks.

## Git review

Click any file in **Git changes** to open a resizable right-side review panel. Unified diffs show old/new line numbers, red deletions, green additions, hunk headers, and Swift syntax highlighting. **All Changes** compares HEAD with the working tree; **Unstaged** compares the index with the working tree; **Staged** compares HEAD with the index. Untracked text files preview as additions; renames and deletions remain reviewable. Binary and oversized files have explicit preview messages. The panel refreshes when Git/source changes are detected, preserves its scroll position while refreshing the same file, and supports selecting/copying text or copying the raw diff. Review uses read-only Git commands with external diff/text-conversion helpers disabled.

Each Git file row shows fixed-width green `+` and red `−` line totals before opening review. Totals compare HEAD with the working tree, matching **All Changes**. Tracked counts use batched NUL-delimited Git numstat, with scoped rename queries to keep identical-file rename pairings accurate; untracked UTF-8 files count as additions. Binary files show **Binary**, and unavailable or oversized untracked previews show a dash. Count updates keep the row controls in place.

Changed-file rows also show the working file’s last modification time in a fixed-width relative-time column. Hover for the exact date/time. Deleted or inaccessible files show a dash; Git commit/staging times are not substituted for edit times.

## Commits, branches and sync

Checkboxes update Git’s staging area. The top checkbox applies to files matching the filter. A minus indicates partial staging. Right-click a partially staged file to stage the remaining edits or unstage the file. A commit includes all staged files, even when filtered out. XcodeRunner blocks commits if another tool changes the index after the last scan or if staged paths fall outside the project. **History** shows the current branch’s commits and opens the patch for a selected commit.

The branch menu lists local branches, remote branches available to check out, and a new branch action. Switching affects the entire repository. Bring local edits along if Git can keep them safely, or stash tracked and untracked files before switching. **Restore stash** reapplies the saved edits and staging state on the original branch, keeping the Git stash as a backup. Resolve conflicts or finish in-progress Git operations before switching.

**Fetch** updates remote references on demand. Incoming and outgoing counts compare the current branch with its upstream. **Pull** requires a clean working tree and fast-forwards only. If histories diverge, reconcile them outside XcodeRunner. **Publish branch** sets an upstream on the first push. Pushes require confirmation and never force updates.

## iOS companion

The Mac and iOS targets compile the same request and response models from `CompanionShared`. The Mac owns the working tree and runs all Git operations. The toolbar’s iPhone toggle shares the current project. **File → iOS Companion** manages the same set of projects and pairing codes. The app-wide store owns the host, so switching projects and closing windows leave that set unchanged. Removing a project also unshares it. The menu bar panel shows the shared project count and can stop all sharing.

The Mac advertises an opaque Bonjour service name that stays the same across sharing sessions until revoked. Each request uses a separate TLS connection with session resumption disabled.

Pairing opens a separate invitation listener for up to five minutes. The QR and manual code contain the invitation name and key. The listener accepts only a pairing request and consumes the invitation before returning the trusted link over TLS. Both apps keep the link in local Keychain storage. Paired devices share the same trusted link and session permissions. iOS restores one Mac on launch and retries reads while the current screen is active.

Turning off the last shared project, choosing **Stop Sharing** or quitting cancels listeners, pending invitations and connections. Sharing stays off on the next launch. Each new session checks its own project selection and write permission. An already-started Git operation can still finish on the Mac. **Forget All Devices** also deletes the Mac’s key, so starting again requires fresh pairing. **Forget Mac** deletes only the mobile copy.

The Mac limits requests to the selected project IDs and repository roots. The phone can request a changed file by its repository-relative path or a patch from the most recent 60 commits. The Mac resolves these against its own file list and history. Write access defaults to off. When enabled, the Mac validates the reviewed revision and checks the current working tree again before passing an action to the same Git queue as the desktop UI. The mobile app never retries a write automatically.

The Mac can change write permission during sharing. Status polls include the last known permission so the phone sees changes even when Git is unchanged. **Select All** and **Deselect All** apply one staging operation to the matching files in the reviewed revision. Selecting skips conflicts and preserves partially staged files. The commit sheet always shows the full project selection. Staging changes the Mac’s index immediately, even if the sheet is later dismissed.

**Discard Changes** applies to unstaged changes in the reviewed revision. A swipe or long press targets one file. The undo arrow targets eligible files matching the current filter. A mixed selection offers a tracked-only choice. After confirmation, the Mac restores tracked files from the Git index with `git restore --worktree`, preserving staged edits and restoring unstaged deletions. Untracked files move to the Mac’s Trash. If Trash is unavailable, the operation reports an error and never falls back to permanent deletion.

**Allow Device Runs** starts on each time a project is shared. You can turn it off per project for the rest of the sharing session. Adding another project preserves existing permissions. All paired companions with this permission can see physical device names and connection states and request a build, install, launch or stop. Device identifiers are replaced with temporary handles. The Mac resolves each request against its own available destinations, scheme, configuration and current operation. A changed operation invalidates pending commands. Turning off access prevents further requests. Queued or active work can still finish on the Mac.

**Allow TestFlight Uploads** is off by default and scoped to a shared project with device runs enabled. The companion requests a preview from the Mac, then confirms its one-use token within two minutes. Revocation, a changed run revision, or a changed Git revision invalidates it. The Mac owns the signing configuration and validates the signed archive’s team, bundle identifier, version and build before exporting to App Store Connect. TestFlight uses its own per-project configuration (Release by default) without syncing version settings across configurations. The existing project status reports upload completion or failure. App Store Connect processing and distribution happen separately.

During export the Mac follows the distribution log announced by the current Xcode process. It maps recognized progress messages to short status labels and sends those to the phone. Metadata completion alone never marks the build uploaded. The export process must finish successfully. An explicit **Use saved archive** choice on Mac lets the user retry a matching archive without rebuilding.

The project toolbar and Run panel share one selection. Play starts the build immediately on the chosen device, defaulting to the Mac’s current physical destination. If the chosen device disappears, Play opens the picker. The companion refreshes physical devices when the panel opens, returns to the foreground or is manually refreshed. While the toolbar or panel is visible it polls the existing Mac run state every two seconds during a build and every five seconds otherwise. Commands are never retried automatically.

The same run response carries the latest build status and a bounded diagnostic report for the shared project. Queued work hides the previous run’s diagnostics. The Mac captures scheme and configuration at the start of the run, uses project-relative locations where possible and sends only filenames for external sources. The report includes up to 20 errors with a 12 KB text budget, warning counts and a count of omitted errors. The iOS copy actions use the displayed report. The companion receives neither whole build logs nor source file contents through this feature.

Opening a review screen, returning to the foreground or pulling to refresh requests a fresh Git scan on the Mac. The project list checks shared projects only. Other screens check the selected project. While visible, Projects, Changes, History and working file diffs check for updates every six seconds. Unchanged snapshots skip retransmitting file lists and patches. If a read fails, the screen marks the review unavailable and retries automatically. A historical commit patch stops polling once loaded.

When pairing fails, check Local Network access on both devices and confirm that the Wi-Fi network allows devices to communicate. Manual code entry works without a camera.

## Branch display

The bottom output bar shows the selected project's current Git branch immediately left of its collapse control, including while collapsed. It refreshes with Git status; detached HEAD shows a shortened revision. The branch has a fixed-width slot with the full name on hover. Narrow layouts use an output dropdown to keep the branch and collapse control visible.

## Xcode archive handoff

Archive handoff starts the selected Xcode installation through NSWorkspace with a clean GUI launch environment, waits up to a minute for it to finish launching, then explicitly opens the `.xcarchive`. An already-running Xcode receives the same native archive-open request. The handoff detects startup exits, timeouts, and immediate post-open crashes; failed handoffs keep the completed archive and reveal it in Finder with a retry action. A launch request being accepted is not treated as proof that Organizer is visible. If Xcode does not bring Organizer forward, choose **Window → Organizer → Archives** in Xcode.

## Run actions

Right-click Play or open the scheme and configuration menu for **Launch Again**, **Archive & Open**, **Upload to TestFlight…**, and **Open Last Archive**. These actions are also available from the app’s **Run** menu. **Open Last Archive** remains visible but disabled until an archive exists.

## Memory measurement

A live development-session snapshot on November 16, 2026, on macOS 27 with Xcode 27 produced these physical-footprint readings from `vmmap -summary <pid>`:

| Process/group | Footprint (MiB) |
|---|---:|
| Xcode main process | 450.9 |
| `lldb-rpc-server` | 2,867.2 |
| Other processes running from the Xcode app bundle | 140.4 |
| **Xcode-location processes combined** | **3,458.5** |
| XcodeRunner production process | 55.0 |

The Xcode group was identified by executable paths under `/Applications/Xcode.app/Contents/`, including build, debugger, and XPC helpers. XcodeRunner 1.0.3 (1) was measured separately from `/Applications/XcodeRunner.app`, running standalone with `launchd` as its parent. The Debug build was no longer running. Three production-runner readings were all 55.0 MiB. Xcode's existing `lldb-rpc-server` remained resident from the development session. Physical footprint was used rather than virtual address-space size or a single resident-memory reading, which misses compressed memory and helper-process costs.

These were existing, simultaneously running processes with different workloads and launch times. No apps were closed and no builds were started for the measurement. Summing these processes is an observed development-tool footprint, not proof that all that memory would be reclaimed by switching workflows. A publishable savings percentage requires matched projects, equivalent idle/build/run phases, the same standalone production build of XcodeRunner, and consistent accounting for compiler, debugger, and simulator services. The README intentionally gives the snapshot without a savings percentage.

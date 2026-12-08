# Releasing to TestFlight

Builds are archived on a Mac with Xcode 27 and uploaded with `make testflight` (plain `xcodebuild`, no extra tools). GitHub's runners don't have Xcode 27 yet, so uploads run locally for now. Xcode Cloud is the planned automation (see the end of this doc).

## One-time setup (owner)

1. **Team ID.** Go to developer.apple.com › Account › Membership details › *Team ID* (10 characters).
2. **Xcode sign-in.** In Xcode › Settings › Accounts, make sure your Apple ID is listed and the team shows *Admin* or *Account Holder*.
3. **Local signing file.**
   ```sh
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   # set DEVELOPMENT_TEAM = <your Team ID>
   make project
   ```
4. **Bundle ID.** The default is `app.openmic.OpenMic` (Config/Signing.xcconfig). The first `make archive` registers it to your team automatically. If Apple says it's taken, set `OPENMIC_BUNDLE_ID = com.<you>.openmic` in Local.xcconfig.
5. **App record.** Go to appstoreconnect.apple.com › Apps › **+** › *New App*:
   - Platform: iOS
   - Name: must be unique on the App Store, e.g. "OpenMic – Conversation Recall" (you can change it later)
   - Primary language: English (U.S.)
   - Bundle ID: pick the one from step 4
   - SKU: `openmic-ios`
   - User access: Full Access
6. **Internal testing group.** Open the app › TestFlight › Internal Testing › **+**. Name the group "Team", add yourself, and turn on *Automatic distribution*.
7. **On your iPhone,** install the **TestFlight** app from the App Store and sign in with the same Apple ID.

## Branches (Harvey decided 2026-12-08)
- `main` is the only long-lived branch and is always releasable. Each change goes on a short-lived branch from `main` and merges back through its own PR.
- TestFlight builds come only from `main`, never from a local merge. Each upload is tagged `build-<build number>`.

## Every release

**Xcode Cloud (default once set up):** every push to `main` archives and uploads to TestFlight (internal). `ci_scripts/ci_post_clone.sh` installs XcodeGen, sets the build number to the UTC timestamp, and generates the project, so the Watch app and widgets are embedded.

**From the Mac (fallback):**
```sh
git checkout main && git pull
make testflight          # archive (Release) + upload; build number = UTC timestamp
git tag build-<number> && git push origin build-<number>
```
- Processing takes 5–30 minutes. You get an email, and the build appears in TestFlight on your phone.
- Internal testers don't need App Review. External testers (up to 10,000 people) need a one-time Beta App Review plus a "What to Test" note.

## Already handled in the repo
- **Export compliance:** `ITSAppUsesNonExemptEncryption = NO` in Info.plist. The app only uses Apple's built-in encryption (HTTPS, file protection), so there's no compliance question on each upload.
- **Privacy:**
  - Usage strings for microphone, speech, location and notifications.
  - `PrivacyInfo.xcprivacy`: no tracking, UserDefaults reason CA92.1.
  - App Privacy "nutrition labels" are filled in App Store Connect before App Store release, not for TestFlight.
- **App icon:** 1024 px, no alpha. This is a placeholder until a final design.
- **Signing:** automatic, with your team, through `-allowProvisioningUpdates`.

## Uploads use an App Store Connect API key (set up 2026-12-06)
Uploads no longer depend on the Xcode › Settings › Accounts sign-in, which kept expiring.
- **Key:** "OpenMic Uploads", *Admin* role (App Manager can't use cloud-managed signing, so export fails), created in App Store Connect › Users and Access › Integrations › App Store Connect API › Team Keys.
- **On the Mac:** the key file is `~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8` (folder 700, file 600). It is never committed.
- **Per checkout:** `Config/asc.env` (gitignored; copy `Config/asc.env.example`) holds `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY_PATH`. Every checkout or worktree that runs `make testflight` needs its own copy, for example `~/Developer/OpenMic` and `~/Developer/OpenMic-watch`.
- The Makefile passes `-authenticationKeyPath/-authenticationKeyID/-authenticationKeyIssuerID` to both `archive` and `-exportArchive` when `Config/asc.env` exists. Without it, Xcode's account sign-in is used.
- **Check without uploading:** `xcrun altool --list-apps --apiKey <KEY_ID> --apiIssuer <ISSUER_ID>` (read-only; lists the team's apps).
- **If the key leaks or is lost:** revoke it in App Store Connect, create a new one and update `Config/asc.env`.

## Phone builds vs TestFlight
- A TestFlight build has the same bundle ID as the build Xcode installs on your iPhone. Installing from TestFlight replaces that build and keeps its data.
- Until you tap Install in TestFlight, your current phone install is untouched.

## Xcode Cloud setup (one time, in Xcode on the Mac)
Xcode Cloud has the newest Xcode on day one, and 25 compute hours a month are included with the membership. GitHub's runners don't have Xcode 27 yet, so Xcode Cloud runs the app tests and uploads.
1. Open the project (`make project`, then open OpenMic.xcodeproj). Go to Product › Xcode Cloud › Create Workflow, and pick the OpenMic app.
2. Grant access to the GitHub repository when asked.
3. Edit the default workflow:
   - **Start condition:** Branch changes on `main`.
   - **Environment:** latest Xcode 27. Add the variable `DEVELOPMENT_TEAM` = your Team ID (not secret).
   - **Actions:** Test (iOS Simulator, scheme OpenMic) and Archive (iOS, Distribution: TestFlight internal testing only).
   - **Post-actions:** TestFlight Internal Testing › group "Team".
4. Add a second workflow, "PR checks", that starts on pull request changes into `main` and has only the Test action.
5. Save and start a build. The first build takes longer while it resolves packages.

The GitHub "App build and tests" job skips with a notice until GitHub's runner image has Xcode 27. Core tests and SwiftLint still run on GitHub.

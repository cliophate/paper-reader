# Paper for iPad

Paper needs iPadOS 26 or later and a Paper server with HTTPS. If your server uses owner login, Paper signs you in through your browser. If login is off, Paper connects directly.

The [iPad app workflow](../../.github/workflows/ios.yml) generates the Xcode project from `project.yml`, packages an unsigned `Paper.ipa`, and runs tests on an iPad simulator. Open a successful run under **Actions**, download **Paper-iPad-unsigned** under **Artifacts**, and unzip it. GitHub keeps the artifact for 14 days.

Follow the [SideStore setup guide](https://docs.sidestore.io/docs/installation/prerequisites) with a free Apple ID. The first setup needs a USB connection to a computer. Linux works with iloader and usbmuxd. Save `Paper.ipa` to Files on the iPad, connect LocalDevVPN, then open SideStore and tap **My Apps** > **+** to pick the file. SideStore signs the app for seven days. Tap its days counter in SideStore to refresh the signing before it expires.

Open Paper and enter your server's HTTPS address. If your server uses a tailnet or another VPN, reconnect to it after installing Paper.

## TestFlight

Bump the patch version in `project.yml` for each TestFlight batch.

Register the explicit bundle ID `io.github.cliophate.paper` in Apple Developer, then create an iOS app in App Store Connect with that bundle ID.

In App Store Connect, open **Users and Access → Integrations → App Store Connect API**. Create a team key with the Admin role and download the `.p8` file. Add these repository secrets under **Settings → Secrets and variables → Actions** on GitHub.

- `APP_STORE_CONNECT_KEY_ID` is the Key ID on the Team Keys page.
- `APP_STORE_CONNECT_ISSUER_ID` is the Issuer ID on the same page.
- `APP_STORE_CONNECT_KEY` is the full text of the downloaded `.p8` file.
- `APPLE_TEAM_ID` is the Team ID under **Membership details** in Apple Developer.

Uploads only happen when someone starts the iPad app workflow by hand (Actions → iPad app → Run workflow). Pushes and pull requests build and test, but never upload.

Once Apple processes the build, open **TestFlight → Internal Testing** for the app in App Store Connect. Create a group, add the build, and invite your App Store Connect account. Accept the invite on your iPad and tap **Install** in TestFlight.

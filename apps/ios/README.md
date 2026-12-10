# Paper for iPad

Paper needs iPadOS 26 or later and a Paper server with HTTPS. If your server uses owner login, Paper signs you in through your browser. If login is off, Paper connects directly.

The [iPad app workflow](../../.github/workflows/ios.yml) generates the Xcode project from `project.yml`, packages an unsigned `Paper.ipa`, and runs tests on an iPad simulator. Open a successful run under **Actions**, download **Paper-iPad-unsigned** under **Artifacts**, and unzip it. GitHub keeps the artifact for 14 days.

Follow the [SideStore setup guide](https://docs.sidestore.io/docs/installation/prerequisites) with a free Apple ID. The first setup needs a USB connection to a computer. Linux works with iloader and usbmuxd. Save `Paper.ipa` to Files on the iPad, connect LocalDevVPN, then open SideStore and tap **My Apps** > **+** to pick the file. SideStore signs the app for seven days. Tap its days counter in SideStore to refresh the signing before it expires.

Open Paper and enter your server's HTTPS address. If your server uses a tailnet or another VPN, reconnect to it after installing Paper.

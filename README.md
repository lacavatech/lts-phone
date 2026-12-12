# LTS Phone

iPhone and Mac softphone for FS PBX: calls through a Flexisip push gateway (rings when the iPhone app
is closed or the phone is locked), several accounts in any FS PBX domain at once, and SMS/MMS with
notifications. One shared Swift package (`Packages/SoftphoneKit`) with separate iOS and macOS app
targets. Accounts are added with a one-time QR code or link from the FS PBX admin screen.

## Build

    brew install xcodegen
    scripts/bootstrap.sh        # Linphone SDK into Vendor/ (checksummed), then LTSPhone.xcodeproj
    open LTSPhone.xcodeproj     # schemes LTSPhone-iOS and LTSPhone-macOS

Set your own development team and bundle identifiers in `project.yml` to sign and run it.
Package tests (macOS, no network): `cd Packages/SoftphoneKit && swift test`.

## Licence

LTS Phone is free software under the GNU Affero General Public License v3 or later (`LICENSE`).
It uses the Linphone SDK (Belledonne Communications), also AGPLv3; see `NOTICE.md`. The apps show
the licence and a link to this source under About.

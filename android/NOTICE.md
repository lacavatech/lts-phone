# Notices

LTS Phone for Android
Copyright (C) 2026 LaCava Technology Solutions

This program is free software: you can redistribute it and/or modify it under the terms of the GNU
Affero General Public License as published by the Free Software Foundation, version 3 of the License,
or (at your option) any later version. It is distributed WITHOUT ANY WARRANTY; without even the implied
warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See `LICENSE` for the full text.

Source: https://github.com/lacavatech/lts-phone (folder `android/`)

## Third-party software

| Component | Version | Licence | Source |
| --- | --- | --- | --- |
| Linphone SDK for Android (liblinphone, belle-sip, mediastreamer2, oRTP, bctoolbox and the libraries it bundles), Belledonne Communications | 5.5.47 | GNU AGPLv3 | https://gitlab.linphone.org/BC/public/linphone-sdk (tag 5.5.47); binaries from Linphone's Maven repository (`org.linphone:linphone-sdk-android`) |
| ZXing core | 3.5.4 | Apache 2.0 | https://github.com/zxing/zxing |
| AndroidX (Jetpack Compose, CameraX, Core, Activity, Lifecycle, Fragment) | see `app/build.gradle.kts` | Apache 2.0 | https://android.googlesource.com/platform/frameworks/support |
| Firebase Cloud Messaging | see `app/build.gradle.kts` | Apache 2.0 (SDK); the service is Google's | https://github.com/firebase/firebase-android-sdk |

## Building

The Firebase configuration (`app/google-services.json`) is not published. To build, create your own
Firebase project for the package name, put its `google-services.json` in `app/`, and set
`FIREBASE_PROJECT_NUMBER` in `app/build.gradle.kts` to that project's number. Push needs a Flexisip
gateway with that project's service account; the app talks to an FS PBX server module and a Flexisip
push gateway over the network, which are separate programs and not part of this source.

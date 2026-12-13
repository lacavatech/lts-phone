# Notices

LTS Phone (iPhone and Mac)
Copyright (C) 2026 LaCava Technology Solutions

This program is free software: you can redistribute it and/or modify it under the terms of the GNU
Affero General Public License as published by the Free Software Foundation, version 3 of the License,
or (at your option) any later version. It is distributed WITHOUT ANY WARRANTY; without even the implied
warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See `LICENSE` for the full text.

Source: https://github.com/lacavatech/lts-phone

## Third-party software

| Component | Version | Licence | Source |
| --- | --- | --- | --- |
| Linphone SDK (liblinphone, belle-sip, mediastreamer2, oRTP, bctoolbox and the libraries it bundles), Belledonne Communications | 5.5.47 | GNU AGPLv3 | https://gitlab.linphone.org/BC/public/linphone-sdk (tag 5.5.47); binaries from https://download.linphone.org/releases/ as fetched by `scripts/fetch-linphone-sdk.sh` |

Modification: the macOS build omits the Linphone SDK's Intel-only `libmswebrtc.so` plugin (see
`scripts/fetch-linphone-sdk.sh`); Linphone's built-in echo canceller is used instead.

The app talks to an FS PBX server module and a Flexisip push gateway over the network. Those are
separate programs and are not part of this source.

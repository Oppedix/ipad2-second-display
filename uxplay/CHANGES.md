# AirPlay receiver library

This is the `lib` folder of [UxPlay](https://github.com/FDH2/UxPlay) 1.74, at commit `026f9ba0a5`. License: GPL-3.0 (see [LICENSE](LICENSE)); some files are LGPL-2.1+ or MIT, as stated in their headers.

Changed on 27 December 2026:

- `mdnsd/dnssd_mdnsd.c`: uses its own host name, because macOS hides receivers that appear to run on the same Mac.
- `mdnsd/mdnsd.c`: announces itself only on the loopback interface.
- `netutils.c`: listens only on loopback, so the receiver can't be reached from the network.
- Removed `dns_sd` and the CMake files, which aren't used here.

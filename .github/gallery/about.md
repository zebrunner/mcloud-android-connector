# Zebrunner MCloud Android Connector

- The only adb server of the device: the Appium and STF containers of the device use it (`connector:5037`).
- USB devices, Wi-Fi devices and emulators by their adb address, the USB devices of a macOS host.
- Waits until the device is fully booted and watches its state; optionally reboots a device that runs out of the UIDs of its apps (`ALLOW_REBOOT`).

The image is a part of [Zebrunner MCloud](https://github.com/zebrunner/mcloud), the device farm of [Zebrunner](https://zebrunner.com/): a container of every Android device of a device host, started by [mcloud-agent](https://github.com/zebrunner/mcloud-agent).

The source code, the documentation and the issues: [zebrunner/mcloud-android-connector](https://github.com/zebrunner/mcloud-android-connector). The license: [Apache License 2.0](https://github.com/zebrunner/mcloud-android-connector/blob/develop/LICENSE).

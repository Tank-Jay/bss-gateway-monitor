# User Service

Android app for station managers. Sections: One Station Data, One Station
Server and Update Firmware.

It shares all screens and BLE code with the Administrator app in
`../mobile_app`, so keep both folders side by side. The differences are set in
`../mobile_app/lib/app_profile.dart`.

Build:

    flutter build apk --release --target-platform android-arm,android-arm64

The Gradle files are not in Git. After a fresh clone, create them first, as
`.github/workflows/build-apk.yml` does for the Administrator app:

    flutter create --project-name user_service --org com.bss.monitor --platforms android .
    flutter pub get
    dart run flutter_launcher_icons
    dart run flutter_native_splash:create
    (cd android && python3 ../../.github/scripts/raise_plugin_compilesdk.py)

Delete the `test/widget_test.dart` that `flutter create` adds.

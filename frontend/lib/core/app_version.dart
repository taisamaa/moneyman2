/// The product release this build of the app belongs to. Shown in Settings and the menu footer.
///
/// Three places carry the release and must agree: this constant, `version:` in pubspec.yaml, and APP_VERSION in backend/main.py.
/// test/core/app_version_test.dart fails if they drift apart. Bump all three when cutting a release (see CONTRIBUTING.md).
///
/// Not the same as [kAppApiVersion] (services/backend_config.dart), which is the API contract version and only changes when the
/// contract breaks.
const String kAppVersion = '0.1.0';

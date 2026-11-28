import Flutter

/// The public source preview omits the private LAN discovery transport.
/// Keep the plugin symbol so the host can initialize without the feature.
final class NativeLanDiscoveryPlugin: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    registrar.publish(NativeLanDiscoveryPlugin())
  }
}

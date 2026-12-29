class TrayPlaceholder {
  const TrayPlaceholder();

  bool get isSupported => false;

  Future<void> show() async {}

  Future<void> hide() async {}
}

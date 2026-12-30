import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

class AppStrings {
  AppStrings(this.locale);

  final Locale locale;

  static const supportedLocales = <Locale>[Locale('en'), Locale('fa')];

  static AppStrings of(BuildContext context) {
    final strings = Localizations.of<AppStrings>(context, AppStrings);
    assert(strings != null, 'AppStrings not found in context');
    return strings ?? AppStrings(const Locale('en'));
  }

  static const LocalizationsDelegate<AppStrings> delegate =
      _AppStringsDelegate();

  static Set<String> get enKeys => _en.keys.toSet();
  static Set<String> get faKeys => _fa.keys.toSet();
  static Map<String, String> get enMap => _en;
  static Map<String, String> get faMap => _fa;

  String _t(String key) {
    final map = locale.languageCode == 'fa' ? _fa : _en;
    return map[key] ?? _en[key] ?? key;
  }

  String get appTitle => _t('appTitle');
  String get home => _t('home');
  String get profiles => _t('profiles');
  String get settings => _t('settings');
  String get connect => _t('connect');
  String get disconnect => _t('disconnect');
  String get connected => _t('connected');
  String get disconnected => _t('disconnected');
  String get connecting => _t('connecting');
  String get noNodeSelected => _t('noNodeSelected');
  String get download => _t('download');
  String get upload => _t('upload');
  String get sessionTime => _t('sessionTime');
  String get exitLatency => _t('exitLatency');
  String get quickSwitch => _t('quickSwitch');
  String get autoPilot => _t('autoPilot');
  String get autoPilotHint => _t('autoPilotHint');
  String get warp => _t('warp');
  String get warpHint => _t('warpHint');
  String get gaming => _t('gaming');
  String get gamingHint => _t('gamingHint');
  String get gamingBatteryNote => _t('gamingBatteryNote');
  String get subscriptionTraffic => _t('subscriptionTraffic');
  String get todayUsage => _t('todayUsage');
  String get weekUsage => _t('weekUsage');
  String get totalLocalUsage => _t('totalLocalUsage');
  String get remainingTraffic => _t('remainingTraffic');
  String get unlimited => _t('unlimited');
  String get daysToExpiry => _t('daysToExpiry');
  String get expired => _t('expired');
  String get last7Days => _t('last7Days');
  String get addProfile => _t('addProfile');
  String get pasteClipboard => _t('pasteClipboard');
  String get scanQr => _t('scanQr');
  String get importFile => _t('importFile');
  String get clipboardEmpty => _t('clipboardEmpty');
  String get importFailed => _t('importFailed');
  String get imported => _t('imported');
  String get unknownFormat => _t('unknownFormat');
  String get nodes => _t('nodes');
  String get noNodes => _t('noNodes');
  String get tcpPing => _t('tcpPing');
  String get realDelay => _t('realDelay');
  String get testAll => _t('testAll');
  String get sortByLatency => _t('sortByLatency');
  String get mtproto => _t('mtproto');
  String get openInTelegram => _t('openInTelegram');
  String get copy => _t('copy');
  String get copied => _t('copied');
  String get delete => _t('delete');
  String get active => _t('active');
  String get timeout => _t('timeout');
  String get qrDesktopPlaceholder => _t('qrDesktopPlaceholder');
  String get decodeQrImage => _t('decodeQrImage');
  String get routing => _t('routing');
  String get routingGlobal => _t('routingGlobal');
  String get routingBypassIran => _t('routingBypassIran');
  String get routingBypassLan => _t('routingBypassLan');
  String get routingAdBlock => _t('routingAdBlock');
  String get customRules => _t('customRules');
  String get customDirectDomains => _t('customDirectDomains');
  String get customProxyDomains => _t('customProxyDomains');
  String get customBlockDomains => _t('customBlockDomains');
  String get onePerLine => _t('onePerLine');
  String get splitTunneling => _t('splitTunneling');
  String get splitTunnelingHint => _t('splitTunnelingHint');
  String get addAppOrProcess => _t('addAppOrProcess');
  String get add => _t('add');
  String get warpMode => _t('warpMode');
  String get warpAll => _t('warpAll');
  String get warpSensitive => _t('warpSensitive');
  String get warpAutoRegister => _t('warpAutoRegister');
  String get warpCustomDomains => _t('warpCustomDomains');
  String get warpStatus => _t('warpStatus');
  String get warpNotRegistered => _t('warpNotRegistered');
  String get warpRegistered => _t('warpRegistered');
  String get jitterLock => _t('jitterLock');
  String get jitterLockHint => _t('jitterLockHint');
  String get aggressiveKeepalive => _t('aggressiveKeepalive');
  String get gameAppsOnly => _t('gameAppsOnly');
  String get gameAppsOnlyHint => _t('gameAppsOnlyHint');
  String get appSection => _t('appSection');
  String get language => _t('language');
  String get theme => _t('theme');
  String get themeDark => _t('themeDark');
  String get themeLight => _t('themeLight');
  String get themeSystem => _t('themeSystem');
  String get subscriptionAutoUpdate => _t('subscriptionAutoUpdate');
  String get hours => _t('hours');
  String get diagnostics => _t('diagnostics');
  String get diagnosticsEmpty => _t('diagnosticsEmpty');
  String get copyRedactedLog => _t('copyRedactedLog');
  String get coreUnavailable => _t('coreUnavailable');
  String get warnings => _t('warnings');
  String get save => _t('save');
  String get cancel => _t('cancel');
  String get close => _t('close');
  String get ms => _t('ms');
  String get support => _t('support');
  String get website => _t('website');
  String get quit => _t('quit');
  String get systemLanguage => _t('systemLanguage');
  String get subscriptionProfile => _t('subscriptionProfile');
  String get importedProfile => _t('importedProfile');
  String get refreshSubscription => _t('refreshSubscription');
  String get probeFailed => _t('probeFailed');
  String get unknown => _t('unknown');
  String get loading => _t('loading');

  static const _en = <String, String>{
    'appTitle': 'UniGate',
    'home': 'Home',
    'profiles': 'Profiles',
    'settings': 'Settings',
    'connect': 'Connect',
    'disconnect': 'Disconnect',
    'connected': 'Connected',
    'disconnected': 'Disconnected',
    'connecting': 'Connecting...',
    'noNodeSelected': 'No node selected. Import a profile first.',
    'download': 'Download',
    'upload': 'Upload',
    'sessionTime': 'Session',
    'exitLatency': 'Exit latency',
    'quickSwitch': 'Quick Switcher',
    'autoPilot': 'Auto-Pilot',
    'autoPilotHint': 'Pick the fastest node automatically',
    'warp': 'WARP Clean Exit',
    'warpHint': 'Route exit traffic through Cloudflare WARP',
    'gaming': 'Gaming Mode',
    'gamingHint': 'Jitter-Lock and aggressive keepalive for games',
    'gamingBatteryNote':
        'Gaming Mode keeps the connection awake and may use more battery and data.',
    'subscriptionTraffic': 'Subscription & Traffic',
    'todayUsage': 'Today',
    'weekUsage': 'Last 7 days',
    'totalLocalUsage': 'Total (local)',
    'remainingTraffic': 'Remaining',
    'unlimited': 'Unlimited',
    'daysToExpiry': 'days left',
    'expired': 'Expired',
    'last7Days': 'Last 7 days',
    'addProfile': 'Add profile',
    'pasteClipboard': 'Paste from clipboard',
    'scanQr': 'Scan QR code',
    'importFile': 'Import file (.conf / .zip / .json / .txt)',
    'clipboardEmpty': 'Clipboard is empty',
    'importFailed': 'Import failed',
    'imported': 'Imported successfully',
    'unknownFormat': 'Unrecognized format',
    'nodes': 'Nodes',
    'noNodes': 'No nodes yet. Tap + to import.',
    'tcpPing': 'TCP ping',
    'realDelay': 'Real delay',
    'testAll': 'Test all',
    'sortByLatency': 'Sort by latency',
    'mtproto': 'MTProto proxies',
    'openInTelegram': 'Open in Telegram',
    'copy': 'Copy',
    'copied': 'Copied',
    'delete': 'Delete',
    'active': 'Active',
    'timeout': 'Timeout',
    'qrDesktopPlaceholder':
        'Camera QR scanning is not available on desktop yet. Decode a QR image instead.',
    'decodeQrImage': 'Decode QR from image',
    'routing': 'Routing',
    'routingGlobal': 'Global',
    'routingBypassIran': 'Bypass Iran',
    'routingBypassLan': 'Bypass Private / LAN',
    'routingAdBlock': 'AdBlock',
    'customRules': 'Custom rules',
    'customDirectDomains': 'Direct domains',
    'customProxyDomains': 'Proxy domains',
    'customBlockDomains': 'Blocked domains',
    'onePerLine': 'One domain per line',
    'splitTunneling': 'Split tunneling',
    'splitTunnelingHint':
        'Apps / processes listed here bypass the tunnel (Android package name or Windows process name).',
    'addAppOrProcess': 'Package or process name',
    'add': 'Add',
    'warpMode': 'WARP mode',
    'warpAll': 'All traffic',
    'warpSensitive': 'Sensitive only',
    'warpAutoRegister': 'Auto-register WARP',
    'warpCustomDomains': 'Sensitive domains',
    'warpStatus': 'WARP status',
    'warpNotRegistered': 'Not registered',
    'warpRegistered': 'Registered',
    'jitterLock': 'Jitter-Lock threshold',
    'jitterLockHint': 'Switch node when jitter exceeds this value',
    'aggressiveKeepalive': 'Aggressive keepalive',
    'gameAppsOnly': 'Game apps only',
    'gameAppsOnlyHint':
        'Apply gaming optimizations only to known game apps/processes.',
    'appSection': 'App',
    'language': 'Language',
    'theme': 'Theme',
    'themeDark': 'Dark',
    'themeLight': 'Light',
    'themeSystem': 'System',
    'subscriptionAutoUpdate': 'Subscription auto-update',
    'hours': 'hours',
    'diagnostics': 'Diagnostics log',
    'diagnosticsEmpty': 'No log entries yet.',
    'copyRedactedLog': 'Copy redacted log',
    'coreUnavailable': 'Core engine is unavailable on this device/build.',
    'warnings': 'Warnings',
    'save': 'Save',
    'cancel': 'Cancel',
    'close': 'Close',
    'ms': 'ms',
    'support': 'Support',
    'website': 'Website',
    'quit': 'Quit',
    'systemLanguage': 'System',
    'subscriptionProfile': 'Subscription',
    'importedProfile': 'Imported profile',
    'refreshSubscription': 'Refresh subscription',
    'probeFailed': 'Failed',
    'unknown': 'Unknown',
    'loading': 'Loading...',
  };

  static const _fa = <String, String>{
    'appTitle': 'یونی‌گیت',
    'home': 'خانه',
    'profiles': 'پروفایل‌ها',
    'settings': 'تنظیمات',
    'connect': 'اتصال',
    'disconnect': 'قطع اتصال',
    'connected': 'متصل',
    'disconnected': 'قطع',
    'connecting': 'در حال اتصال...',
    'noNodeSelected': 'گرهی انتخاب نشده است. ابتدا یک پروفایل وارد کنید.',
    'download': 'دانلود',
    'upload': 'آپلود',
    'sessionTime': 'مدت جلسه',
    'exitLatency': 'تأخیر خروجی',
    'quickSwitch': 'تعویض سریع',
    'autoPilot': 'خلبان خودکار',
    'autoPilotHint': 'انتخاب خودکار سریع‌ترین گره',
    'warp': 'خروجی تمیز WARP',
    'warpHint': 'عبور ترافیک خروجی از Cloudflare WARP',
    'gaming': 'حالت بازی',
    'gamingHint': 'قفل جیتر و زنده‌نگه‌داری تهاجمی برای بازی‌ها',
    'gamingBatteryNote':
        'حالت بازی اتصال را بیدار نگه می‌دارد و ممکن است باتری و داده بیشتری مصرف کند.',
    'subscriptionTraffic': 'اشتراک و ترافیک',
    'todayUsage': 'امروز',
    'weekUsage': '۷ روز گذشته',
    'totalLocalUsage': 'مجموع (محلی)',
    'remainingTraffic': 'باقی‌مانده',
    'unlimited': 'نامحدود',
    'daysToExpiry': 'روز مانده',
    'expired': 'منقضی شده',
    'last7Days': '۷ روز گذشته',
    'addProfile': 'افزودن پروفایل',
    'pasteClipboard': 'چسباندن از کلیپ‌بورد',
    'scanQr': 'اسکن کد QR',
    'importFile': 'وارد کردن فایل (.conf / .zip / .json / .txt)',
    'clipboardEmpty': 'کلیپ‌بورد خالی است',
    'importFailed': 'وارد کردن ناموفق بود',
    'imported': 'با موفقیت وارد شد',
    'unknownFormat': 'قالب ناشناخته',
    'nodes': 'گره‌ها',
    'noNodes': 'هنوز گرهی نیست. برای وارد کردن روی + بزنید.',
    'tcpPing': 'پینگ TCP',
    'realDelay': 'تأخیر واقعی',
    'testAll': 'تست همه',
    'sortByLatency': 'مرتب‌سازی بر اساس تأخیر',
    'mtproto': 'پروکسی‌های MTProto',
    'openInTelegram': 'باز کردن در تلگرام',
    'copy': 'کپی',
    'copied': 'کپی شد',
    'delete': 'حذف',
    'active': 'فعال',
    'timeout': 'زمان تمام شد',
    'qrDesktopPlaceholder':
        'اسکن QR با دوربین هنوز روی دسکتاپ در دسترس نیست. به‌جای آن تصویر QR را رمزگشایی کنید.',
    'decodeQrImage': 'رمزگشایی QR از تصویر',
    'routing': 'مسیریابی',
    'routingGlobal': 'سراسری',
    'routingBypassIran': 'عبور مستقیم ایران',
    'routingBypassLan': 'عبور مستقیم شبکه خصوصی / محلی',
    'routingAdBlock': 'مسدودسازی تبلیغات',
    'customRules': 'قوانین سفارشی',
    'customDirectDomains': 'دامنه‌های مستقیم',
    'customProxyDomains': 'دامنه‌های پروکسی',
    'customBlockDomains': 'دامنه‌های مسدود',
    'onePerLine': 'هر دامنه در یک خط',
    'splitTunneling': 'تونل تقسیم‌شده',
    'splitTunnelingHint':
        'برنامه‌ها / پردازش‌های این فهرست از تونل عبور نمی‌کنند (نام پکیج اندروید یا نام پردازش ویندوز).',
    'addAppOrProcess': 'نام پکیج یا پردازش',
    'add': 'افزودن',
    'warpMode': 'حالت WARP',
    'warpAll': 'همه ترافیک',
    'warpSensitive': 'فقط حساس',
    'warpAutoRegister': 'ثبت خودکار WARP',
    'warpCustomDomains': 'دامنه‌های حساس',
    'warpStatus': 'وضعیت WARP',
    'warpNotRegistered': 'ثبت نشده',
    'warpRegistered': 'ثبت شده',
    'jitterLock': 'آستانه قفل جیتر',
    'jitterLockHint': 'وقتی جیتر از این مقدار بیشتر شد گره عوض شود',
    'aggressiveKeepalive': 'زنده‌نگه‌داری تهاجمی',
    'gameAppsOnly': 'فقط برنامه‌های بازی',
    'gameAppsOnlyHint':
        'بهینه‌سازی‌های بازی فقط برای برنامه‌ها/پردازش‌های شناخته‌شده بازی اعمال شود.',
    'appSection': 'برنامه',
    'language': 'زبان',
    'theme': 'پوسته',
    'themeDark': 'تیره',
    'themeLight': 'روشن',
    'themeSystem': 'سیستم',
    'subscriptionAutoUpdate': 'به‌روزرسانی خودکار اشتراک',
    'hours': 'ساعت',
    'diagnostics': 'گزارش تشخیصی',
    'diagnosticsEmpty': 'هنوز گزارشی ثبت نشده است.',
    'copyRedactedLog': 'کپی گزارش پاک‌سازی‌شده',
    'coreUnavailable': 'موتور هسته در این دستگاه/ساخت در دسترس نیست.',
    'warnings': 'هشدارها',
    'save': 'ذخیره',
    'cancel': 'لغو',
    'close': 'بستن',
    'ms': 'میلی‌ثانیه',
    'support': 'پشتیبانی',
    'website': 'وب‌سایت',
    'quit': 'خروج',
    'systemLanguage': 'سیستم',
    'subscriptionProfile': 'اشتراک',
    'importedProfile': 'پروفایل واردشده',
    'refreshSubscription': 'به‌روزرسانی اشتراک',
    'probeFailed': 'ناموفق',
    'unknown': 'نامشخص',
    'loading': 'در حال بارگذاری...',
  };
}

class _AppStringsDelegate extends LocalizationsDelegate<AppStrings> {
  const _AppStringsDelegate();

  @override
  bool isSupported(Locale locale) =>
      locale.languageCode == 'en' || locale.languageCode == 'fa';

  @override
  Future<AppStrings> load(Locale locale) =>
      SynchronousFuture<AppStrings>(AppStrings(locale));

  @override
  bool shouldReload(_AppStringsDelegate old) => false;
}

/// Resolves the effective UI locale from the persisted [choice]
/// ('system' | 'en' | 'fa') and the device locales in preference
/// order. An explicit choice wins; otherwise the first supported
/// device language is used (a Persian device gets Persian), falling
/// back to English.
Locale resolveAppLocale(String choice, List<Locale> deviceLocales) {
  if (choice == 'en' || choice == 'fa') return Locale(choice);
  for (final locale in deviceLocales) {
    if (locale.languageCode == 'fa' || locale.languageCode == 'en') {
      return Locale(locale.languageCode);
    }
  }
  return const Locale('en');
}

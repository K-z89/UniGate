class SubscriptionInfo {
  const SubscriptionInfo({
    this.upload = 0,
    this.download = 0,
    this.total = 0,
    this.expire = 0,
    this.title,
    this.updateIntervalHours,
    this.supportUrl,
    this.webPageUrl,
  });

  final int upload;
  final int download;
  final int total;
  final int expire;
  final String? title;
  final int? updateIntervalHours;
  final String? supportUrl;
  final String? webPageUrl;

  int get used => upload + download;
  bool get isUnlimited => total <= 0;
  int? get remainingBytes =>
      isUnlimited ? null : (total - used).clamp(0, total).toInt();
  double? get usedFraction =>
      isUnlimited ? null : (used / total).clamp(0.0, 1.0).toDouble();

  bool isExpiredAt(DateTime now) =>
      expire > 0 && now.millisecondsSinceEpoch ~/ 1000 >= expire;

  int? daysToExpiry(DateTime now) {
    if (expire <= 0) return null;
    final expiry =
        DateTime.fromMillisecondsSinceEpoch(expire * 1000, isUtc: true);
    final diff = expiry.difference(now.toUtc());
    if (diff.isNegative) return 0;
    return (diff.inSeconds / Duration.secondsPerDay).ceil();
  }

  factory SubscriptionInfo.fromJson(Map<String, dynamic> json) {
    int asInt(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
    return SubscriptionInfo(
      upload: asInt(json['upload']),
      download: asInt(json['download']),
      total: asInt(json['total']),
      expire: asInt(json['expire']),
      title: json['title'] as String?,
      updateIntervalHours:
          (json['updateInterval'] ?? json['update_interval_hours']) == null
              ? null
              : asInt(json['updateInterval'] ?? json['update_interval_hours']),
      supportUrl: (json['supportUrl'] ?? json['support_url']) as String?,
      webPageUrl: (json['webPageUrl'] ?? json['web_page_url']) as String?,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'upload': upload,
        'download': download,
        'total': total,
        'expire': expire,
        'title': title,
        'updateInterval': updateIntervalHours,
        'supportUrl': supportUrl,
        'webPageUrl': webPageUrl,
      };
}

class Profile {
  const Profile({
    required this.id,
    required this.title,
    required this.sourceType,
    this.subscriptionSecretKey,
    this.subscription,
    required this.createdAtMs,
    this.updatedAtMs = 0,
  });

  final String id;
  final String title;
  final String sourceType;
  final String? subscriptionSecretKey;
  final SubscriptionInfo? subscription;
  final int createdAtMs;

  /// Last successful subscription refresh (epoch ms); 0 means never, in
  /// which case [createdAtMs] is the scheduling baseline.
  final int updatedAtMs;

  bool get isSubscription => subscriptionSecretKey != null;

  int get lastUpdatedMs => updatedAtMs > 0 ? updatedAtMs : createdAtMs;

  Profile copyWith({
    String? title,
    SubscriptionInfo? subscription,
    int? updatedAtMs,
  }) {
    return Profile(
      id: id,
      title: title ?? this.title,
      sourceType: sourceType,
      subscriptionSecretKey: subscriptionSecretKey,
      subscription: subscription ?? this.subscription,
      createdAtMs: createdAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }
}

class NodeProfile {
  const NodeProfile({
    required this.id,
    required this.profileId,
    required this.name,
    required this.protocol,
    required this.server,
    required this.port,
    required this.secretKey,
  });

  final String id;
  final String profileId;
  final String name;
  final String protocol;
  final String server;
  final int port;
  final String secretKey;

  String get tag => id;
}

class MtProtoProxy {
  const MtProtoProxy({
    required this.id,
    required this.profileId,
    required this.name,
    required this.host,
    required this.port,
    required this.secretKey,
  });

  final String id;
  final String profileId;
  final String name;
  final String host;
  final int port;
  final String secretKey;
}

class UsageDay {
  const UsageDay({
    required this.day,
    required this.upBytes,
    required this.downBytes,
  });

  final String day;
  final int upBytes;
  final int downBytes;

  int get totalBytes => upBytes + downBytes;

  UsageDay plus(int up, int down) =>
      UsageDay(day: day, upBytes: upBytes + up, downBytes: downBytes + down);
}

enum RoutingPreset { global, bypassIran, bypassLan, adBlock }

enum WarpMode { all, sensitive }

class AppSettings {
  const AppSettings({
    this.localeCode = 'en',
    this.themeMode = 'system',
    this.routingPreset = RoutingPreset.bypassIran,
    this.customDirectDomains = const <String>[],
    this.customProxyDomains = const <String>[],
    this.customBlockDomains = const <String>[],
    this.splitTunnelApps = const <String>[],
    this.autoPilot = false,
    this.warpEnabled = false,
    this.warpMode = WarpMode.sensitive,
    this.warpDomains = const <String>[],
    this.warpRegistered = false,
    this.gamingEnabled = false,
    this.jitterThresholdMs = 30,
    this.aggressiveKeepalive = true,
    this.gameAppsOnly = false,
    this.subscriptionUpdateHours = 12,
    this.activeNodeId,
    this.activeProfileId,
  });

  final String localeCode;
  final String themeMode;
  final RoutingPreset routingPreset;
  final List<String> customDirectDomains;
  final List<String> customProxyDomains;
  final List<String> customBlockDomains;
  final List<String> splitTunnelApps;
  final bool autoPilot;
  final bool warpEnabled;
  final WarpMode warpMode;
  final List<String> warpDomains;
  final bool warpRegistered;
  final bool gamingEnabled;
  final int jitterThresholdMs;
  final bool aggressiveKeepalive;
  final bool gameAppsOnly;
  final int subscriptionUpdateHours;
  final String? activeNodeId;
  final String? activeProfileId;

  AppSettings copyWith({
    String? localeCode,
    String? themeMode,
    RoutingPreset? routingPreset,
    List<String>? customDirectDomains,
    List<String>? customProxyDomains,
    List<String>? customBlockDomains,
    List<String>? splitTunnelApps,
    bool? autoPilot,
    bool? warpEnabled,
    WarpMode? warpMode,
    List<String>? warpDomains,
    bool? warpRegistered,
    bool? gamingEnabled,
    int? jitterThresholdMs,
    bool? aggressiveKeepalive,
    bool? gameAppsOnly,
    int? subscriptionUpdateHours,
    String? activeNodeId,
    String? activeProfileId,
    bool clearActiveNode = false,
  }) {
    return AppSettings(
      localeCode: localeCode ?? this.localeCode,
      themeMode: themeMode ?? this.themeMode,
      routingPreset: routingPreset ?? this.routingPreset,
      customDirectDomains: customDirectDomains ?? this.customDirectDomains,
      customProxyDomains: customProxyDomains ?? this.customProxyDomains,
      customBlockDomains: customBlockDomains ?? this.customBlockDomains,
      splitTunnelApps: splitTunnelApps ?? this.splitTunnelApps,
      autoPilot: autoPilot ?? this.autoPilot,
      warpEnabled: warpEnabled ?? this.warpEnabled,
      warpMode: warpMode ?? this.warpMode,
      warpDomains: warpDomains ?? this.warpDomains,
      warpRegistered: warpRegistered ?? this.warpRegistered,
      gamingEnabled: gamingEnabled ?? this.gamingEnabled,
      jitterThresholdMs: jitterThresholdMs ?? this.jitterThresholdMs,
      aggressiveKeepalive: aggressiveKeepalive ?? this.aggressiveKeepalive,
      gameAppsOnly: gameAppsOnly ?? this.gameAppsOnly,
      subscriptionUpdateHours:
          subscriptionUpdateHours ?? this.subscriptionUpdateHours,
      activeNodeId:
          clearActiveNode ? null : (activeNodeId ?? this.activeNodeId),
      activeProfileId: activeProfileId ?? this.activeProfileId,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'localeCode': localeCode,
        'themeMode': themeMode,
        'routingPreset': routingPreset.name,
        'customDirectDomains': customDirectDomains,
        'customProxyDomains': customProxyDomains,
        'customBlockDomains': customBlockDomains,
        'splitTunnelApps': splitTunnelApps,
        'autoPilot': autoPilot,
        'warpEnabled': warpEnabled,
        'warpMode': warpMode.name,
        'warpDomains': warpDomains,
        'warpRegistered': warpRegistered,
        'gamingEnabled': gamingEnabled,
        'jitterThresholdMs': jitterThresholdMs,
        'aggressiveKeepalive': aggressiveKeepalive,
        'gameAppsOnly': gameAppsOnly,
        'subscriptionUpdateHours': subscriptionUpdateHours,
        'activeNodeId': activeNodeId,
        'activeProfileId': activeProfileId,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    List<String> asList(Object? v) =>
        v is List ? v.map((e) => '$e').toList() : const <String>[];
    return AppSettings(
      localeCode: json['localeCode'] as String? ?? 'en',
      themeMode: json['themeMode'] as String? ?? 'system',
      routingPreset: RoutingPreset.values.firstWhere(
        (e) => e.name == json['routingPreset'],
        orElse: () => RoutingPreset.bypassIran,
      ),
      customDirectDomains: asList(json['customDirectDomains']),
      customProxyDomains: asList(json['customProxyDomains']),
      customBlockDomains: asList(json['customBlockDomains']),
      splitTunnelApps: asList(json['splitTunnelApps']),
      autoPilot: json['autoPilot'] as bool? ?? false,
      warpEnabled: json['warpEnabled'] as bool? ?? false,
      warpMode: WarpMode.values.firstWhere(
        (e) => e.name == json['warpMode'],
        orElse: () => WarpMode.sensitive,
      ),
      warpDomains: asList(json['warpDomains']),
      warpRegistered: json['warpRegistered'] as bool? ?? false,
      gamingEnabled: json['gamingEnabled'] as bool? ?? false,
      jitterThresholdMs: (json['jitterThresholdMs'] as num?)?.toInt() ?? 30,
      aggressiveKeepalive: json['aggressiveKeepalive'] as bool? ?? true,
      gameAppsOnly: json['gameAppsOnly'] as bool? ?? false,
      subscriptionUpdateHours:
          (json['subscriptionUpdateHours'] as num?)?.toInt() ?? 12,
      activeNodeId: json['activeNodeId'] as String?,
      activeProfileId: json['activeProfileId'] as String?,
    );
  }
}

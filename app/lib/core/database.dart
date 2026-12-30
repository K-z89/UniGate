import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'models.dart';

class AppDatabase {
  AppDatabase({DatabaseFactory? factory, String? path})
      : _factory = factory,
        _path = path;

  final DatabaseFactory? _factory;
  final String? _path;

  // Cache the open future, not just the result: settings, library,
  // usage and the scheduler all hit the database concurrently at
  // startup, and each must share one open instead of racing several.
  Future<Database>? _opening;

  Future<Database> get _database => _opening ??= _open();

  Future<Database> _open() async {
    final path = _path ??
        p.join((await getApplicationSupportDirectory()).path, 'unigate.db');
    final factory = _factory ?? databaseFactory;
    return factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 2,
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) {
            await db.execute(
              'ALTER TABLE profiles ADD COLUMN updated_at INTEGER NOT NULL '
              'DEFAULT 0',
            );
            await db.execute(
              'UPDATE profiles SET updated_at = created_at',
            );
          }
        },
        onCreate: (db, version) async {
          await db.execute('''
          CREATE TABLE profiles(
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            source_type TEXT NOT NULL,
            subscription_secret_key TEXT,
            subscription_json TEXT,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL DEFAULT 0
          )''');
          await db.execute('''
          CREATE TABLE nodes(
            id TEXT PRIMARY KEY,
            profile_id TEXT NOT NULL,
            name TEXT NOT NULL,
            protocol TEXT NOT NULL,
            server TEXT NOT NULL,
            port INTEGER NOT NULL,
            secret_key TEXT NOT NULL
          )''');
          await db.execute('''
          CREATE TABLE mtproto(
            id TEXT PRIMARY KEY,
            profile_id TEXT NOT NULL,
            name TEXT NOT NULL,
            host TEXT NOT NULL,
            port INTEGER NOT NULL,
            secret_key TEXT NOT NULL
          )''');
          await db.execute('''
          CREATE TABLE usage_daily(
            day TEXT PRIMARY KEY,
            up_bytes INTEGER NOT NULL DEFAULT 0,
            down_bytes INTEGER NOT NULL DEFAULT 0
          )''');
          await db.execute('''
          CREATE TABLE settings(
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )''');
        },
      ),
    );
  }

  Future<void> insertProfile(Profile profile) async {
    final db = await _database;
    await db.insert(
      'profiles',
      <String, Object?>{
        'id': profile.id,
        'title': profile.title,
        'source_type': profile.sourceType,
        'subscription_secret_key': profile.subscriptionSecretKey,
        'subscription_json': profile.subscription == null
            ? null
            : jsonEncode(profile.subscription!.toJson()),
        'created_at': profile.createdAtMs,
        'updated_at': profile.updatedAtMs,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<Profile>> profiles() async {
    final db = await _database;
    final rows = await db.query('profiles', orderBy: 'created_at DESC');
    return rows.map((row) {
      final subJson = row['subscription_json'] as String?;
      return Profile(
        id: row['id']! as String,
        title: row['title']! as String,
        sourceType: row['source_type']! as String,
        subscriptionSecretKey: row['subscription_secret_key'] as String?,
        subscription: subJson == null
            ? null
            : SubscriptionInfo.fromJson(
                jsonDecode(subJson) as Map<String, dynamic>,
              ),
        createdAtMs: (row['created_at']! as num).toInt(),
        updatedAtMs: (row['updated_at'] as num?)?.toInt() ?? 0,
      );
    }).toList();
  }

  Future<void> deleteProfile(String profileId) async {
    final db = await _database;
    await db.transaction((txn) async {
      await txn
          .delete('nodes', where: 'profile_id = ?', whereArgs: [profileId]);
      await txn
          .delete('mtproto', where: 'profile_id = ?', whereArgs: [profileId]);
      await txn.delete('profiles', where: 'id = ?', whereArgs: [profileId]);
    });
  }

  /// Records a successful subscription refresh: new quota metadata and the
  /// refresh timestamp the auto-update scheduler bases due checks on.
  Future<void> updateProfileSubscription(
    String profileId,
    SubscriptionInfo? subscription,
    int updatedAtMs, {
    String? title,
  }) async {
    final db = await _database;
    await db.update(
      'profiles',
      <String, Object?>{
        'subscription_json':
            subscription == null ? null : jsonEncode(subscription.toJson()),
        'updated_at': updatedAtMs,
        if (title != null) 'title': title,
      },
      where: 'id = ?',
      whereArgs: <Object?>[profileId],
    );
  }

  /// Removes a profile's nodes/MTProto rows (secrets are deleted by the
  /// caller) ahead of storing a refreshed subscription payload.
  Future<void> deleteProfileChildren(String profileId) async {
    final db = await _database;
    await db.transaction((txn) async {
      await txn
          .delete('nodes', where: 'profile_id = ?', whereArgs: [profileId]);
      await txn
          .delete('mtproto', where: 'profile_id = ?', whereArgs: [profileId]);
    });
  }

  /// Inserts a whole import's children in ONE transaction with a batch.
  /// The old per-node `db.insert` loop paid a journal fsync per node,
  /// which made large subscription imports crawl on Windows. Secrets
  /// must already be in secure storage before this is called, so a
  /// failure here leaves no half-visible profile behind.
  Future<void> insertProfileChildren({
    required List<NodeProfile> nodes,
    required List<MtProtoProxy> mtproto,
  }) async {
    if (nodes.isEmpty && mtproto.isEmpty) return;
    final db = await _database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final node in nodes) {
        batch.insert(
          'nodes',
          <String, Object?>{
            'id': node.id,
            'profile_id': node.profileId,
            'name': node.name,
            'protocol': node.protocol,
            'server': node.server,
            'port': node.port,
            'secret_key': node.secretKey,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      for (final proxy in mtproto) {
        batch.insert(
          'mtproto',
          <String, Object?>{
            'id': proxy.id,
            'profile_id': proxy.profileId,
            'name': proxy.name,
            'host': proxy.host,
            'port': proxy.port,
            'secret_key': proxy.secretKey,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> insertNode(NodeProfile node) async {
    final db = await _database;
    await db.insert(
      'nodes',
      <String, Object?>{
        'id': node.id,
        'profile_id': node.profileId,
        'name': node.name,
        'protocol': node.protocol,
        'server': node.server,
        'port': node.port,
        'secret_key': node.secretKey,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<NodeProfile>> nodes() async {
    final db = await _database;
    final rows = await db.query('nodes', orderBy: 'name ASC');
    return rows
        .map(
          (row) => NodeProfile(
            id: row['id']! as String,
            profileId: row['profile_id']! as String,
            name: row['name']! as String,
            protocol: row['protocol']! as String,
            server: row['server']! as String,
            port: (row['port']! as num).toInt(),
            secretKey: row['secret_key']! as String,
          ),
        )
        .toList();
  }

  Future<void> insertMtProto(MtProtoProxy proxy) async {
    final db = await _database;
    await db.insert(
      'mtproto',
      <String, Object?>{
        'id': proxy.id,
        'profile_id': proxy.profileId,
        'name': proxy.name,
        'host': proxy.host,
        'port': proxy.port,
        'secret_key': proxy.secretKey,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<MtProtoProxy>> mtprotoProxies() async {
    final db = await _database;
    final rows = await db.query('mtproto', orderBy: 'name ASC');
    return rows
        .map(
          (row) => MtProtoProxy(
            id: row['id']! as String,
            profileId: row['profile_id']! as String,
            name: row['name']! as String,
            host: row['host']! as String,
            port: (row['port']! as num).toInt(),
            secretKey: row['secret_key']! as String,
          ),
        )
        .toList();
  }

  Future<List<UsageDay>> usageDays() async {
    final db = await _database;
    final rows = await db.query('usage_daily', orderBy: 'day ASC');
    return rows
        .map(
          (row) => UsageDay(
            day: row['day']! as String,
            upBytes: (row['up_bytes']! as num).toInt(),
            downBytes: (row['down_bytes']! as num).toInt(),
          ),
        )
        .toList();
  }

  Future<void> addUsage(String day, int upBytes, int downBytes) async {
    final db = await _database;
    await db.rawInsert(
      'INSERT INTO usage_daily(day, up_bytes, down_bytes) VALUES(?, ?, ?) '
      'ON CONFLICT(day) DO UPDATE SET '
      'up_bytes = up_bytes + excluded.up_bytes, '
      'down_bytes = down_bytes + excluded.down_bytes',
      <Object?>[day, upBytes, downBytes],
    );
  }

  Future<AppSettings> loadSettings() async {
    final db = await _database;
    final rows = await db.query(
      'settings',
      where: 'key = ?',
      whereArgs: <Object?>['app_settings'],
      limit: 1,
    );
    if (rows.isEmpty) return const AppSettings();
    try {
      return AppSettings.fromJson(
        jsonDecode(rows.first['value']! as String) as Map<String, dynamic>,
      );
    } on FormatException {
      return const AppSettings();
    }
  }

  Future<void> saveSettings(AppSettings settings) async {
    final db = await _database;
    await db.insert(
      'settings',
      <String, Object?>{
        'key': 'app_settings',
        'value': jsonEncode(settings.toJson()),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}

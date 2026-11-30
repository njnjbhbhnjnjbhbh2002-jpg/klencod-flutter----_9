import 'dart:async';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart'
    show CollectionReference, FirebaseFirestore, WriteBatch;
import 'package:firebase_auth/firebase_auth.dart'
    show FirebaseAuth, FirebaseAuthException, GoogleAuthProvider, User;
import 'package:firebase_core/firebase_core.dart'
    show Firebase, FirebaseException;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'firebase_options.dart';

// ===================== core/theme.dart =====================
const Color brandBlue = Color(0xFF1769E0);
const Color pageBackground = Color(0xFFF4F7FB);
const Color ink = Color(0xFF202938);
const Color green = Color(0xFF159B72);
const Color red = Color(0xFFD94A4A);
const Color cardBorder = Color(0xFFE7ECF3);

ThemeData buildAppTheme() {
  OutlineInputBorder border(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: color, width: width),
      );

  return ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(seedColor: brandBlue),
    scaffoldBackgroundColor: pageBackground,
    appBarTheme: const AppBarTheme(
      backgroundColor: pageBackground,
      foregroundColor: ink,
      centerTitle: false,
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      border: border(Colors.transparent),
      enabledBorder: border(const Color(0xFFE4EAF2)),
      focusedBorder: border(brandBlue, 1.5),
      errorBorder: border(red),
      focusedErrorBorder: border(red, 1.5),
    ),
  );
}

// ===================== core/errors.dart =====================
/// خطأ منطقي تُعرض رسالته للمستخدم مباشرة.
class AppException implements Exception {
  final String message;
  const AppException(this.message);

  @override
  String toString() => message;
}

String errorText(Object e) =>
    e is AppException ? e.message : 'حدث خطأ غير متوقع، حاول مرة أخرى.';

// ===================== core/format.dart =====================
final Random _rng = Random.secure();

String generateSyncId() {
  final now = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  final rand = List.generate(12, (_) => _rng.nextInt(36).toRadixString(36)).join();
  return '${now}_$rand';
}

/// تحويل الأرقام العربية/الفارسية إلى لاتينية.
String toLatinDigits(String input) {
  const arabic = '٠١٢٣٤٥٦٧٨٩';
  const persian = '۰۱۲۳۴۵۶۷۸۹';
  final out = StringBuffer();
  for (final ch in input.split('')) {
    var i = arabic.indexOf(ch);
    if (i < 0) i = persian.indexOf(ch);
    out.write(i >= 0 ? '$i' : ch);
  }
  return out.toString();
}

const int maxAmount = 900000000000000;

/// يحلل مبلغًا صحيحًا (دينار بلا كسور). يقبل الفواصل والأرقام العربية.
int? parseAmount(String? input) {
  if (input == null) return null;
  final cleaned = toLatinDigits(input).replaceAll(RegExp(r'[,٬،\s]'), '');
  if (!RegExp(r'^\d+$').hasMatch(cleaned)) return null;
  final value = int.tryParse(cleaned);
  if (value == null || value > maxAmount) return null;
  return value;
}

String money(num value) {
  final text = value.round().toString().replaceAllMapped(
        RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
        (m) => '${m[1]},',
      );
  return '$text د.ع';
}

String formatDate(DateTime d) => '${d.year}/${d.month}/${d.day}';

String formatTime24(DateTime d) {
  final h = d.hour.toString().padLeft(2, '0');
  final m = d.minute.toString().padLeft(2, '0');
  return '$h:$m';
}

// ===================== data/models.dart =====================
class Debt {
  final int id;
  final String syncId;
  final int personId;
  final String personName;
  final String phone;
  final String title;
  final String note;
  final int amount;
  final int paid;
  final DateTime createdAt;

  const Debt({
    required this.id,
    required this.syncId,
    required this.personId,
    required this.personName,
    required this.phone,
    required this.title,
    required this.note,
    required this.amount,
    required this.paid,
    required this.createdAt,
  });

  int get remaining => amount > paid ? amount - paid : 0;
  bool get settled => remaining <= 0;
  double get progress =>
      amount <= 0 ? 0.0 : (paid / amount).clamp(0.0, 1.0).toDouble();

  factory Debt.fromMap(Map<String, Object?> m) {
    final rawSync = (m['sync_id'] as String?)?.trim();
    final id = m['id'] as int;
    return Debt(
      id: id,
      syncId: (rawSync != null && rawSync.isNotEmpty) ? rawSync : 'local_$id',
      personId: m['person_id'] as int,
      personName: m['person_name'] as String,
      phone: (m['phone'] as String?) ?? '',
      title: m['title'] as String,
      note: (m['note'] as String?) ?? '',
      amount: (m['amount'] as num).round(),
      paid: (m['paid'] as num).round(),
      createdAt:
          DateTime.tryParse(m['created_at'] as String) ?? DateTime.now(),
    );
  }
}

class Payment {
  final int id;
  final int debtId;
  final int amount;
  final String note;
  final DateTime paidAt;

  const Payment({
    required this.id,
    required this.debtId,
    required this.amount,
    required this.note,
    required this.paidAt,
  });

  factory Payment.fromMap(Map<String, Object?> m) => Payment(
        id: m['id'] as int,
        debtId: m['debt_id'] as int,
        amount: (m['amount'] as num).round(),
        note: (m['note'] as String?) ?? '',
        paidAt: DateTime.tryParse(m['paid_at'] as String) ?? DateTime.now(),
      );
}

class DebtSummary {
  final int total;
  final int paid;
  const DebtSummary(this.total, this.paid);

  int get remaining => total > paid ? total - paid : 0;

  factory DebtSummary.from(List<Debt> debts) {
    var total = 0;
    var paid = 0;
    for (final d in debts) {
      total += d.amount;
      paid += d.paid;
    }
    return DebtSummary(total, paid);
  }
}

/// حساب شخص واحد: كل ديونه مجمّعة مع الإجمالي.
class PersonAccount {
  final int personId;
  final String name;
  final String phone;
  final List<Debt> debts; // الأحدث أولًا

  const PersonAccount({
    required this.personId,
    required this.name,
    required this.phone,
    required this.debts,
  });

  int get total => debts.fold(0, (s, d) => s + d.amount);
  int get paid => debts.fold(0, (s, d) => s + d.paid);
  int get remaining => total > paid ? total - paid : 0;
  bool get settled => remaining <= 0;
  double get progress =>
      total <= 0 ? 0.0 : (paid / total).clamp(0.0, 1.0).toDouble();

  static List<PersonAccount> group(List<Debt> debts) {
    final map = <int, List<Debt>>{};
    for (final d in debts) {
      (map[d.personId] ??= []).add(d);
    }
    return [
      for (final e in map.entries)
        PersonAccount(
          personId: e.key,
          name: e.value.first.personName,
          phone: e.value.first.phone,
          debts: e.value,
        )
    ];
  }
}

// ===================== data/database.dart =====================
class DebtDatabase {
  DebtDatabase._();
  static final DebtDatabase instance = DebtDatabase._();

  Database? _db;
  Future<Database>? _opening;

  /// إشعار موحد لأي تعديل على البيانات المحلية (للشاشات والنسخ التلقائي).
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  /// يُستدعى بعد أي تعديل على البيانات (يستخدمه النسخ الاحتياطي التلقائي).
  static void Function()? onChanged;

  void _changed() {
    changes.value++;
    onChanged?.call();
  }

  Future<Database> get database async {
    final existing = _db;
    if (existing != null) return existing;
    try {
      return _db = await (_opening ??= _open());
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }

  Future<Database> _open() async {
    final root = await getDatabasesPath();
    return openDatabase(
      p.join(root, 'debt_manager.db'),
      version: 4,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE people (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            phone TEXT NOT NULL DEFAULT '',
            created_at TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE debts (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            sync_id TEXT NOT NULL UNIQUE,
            person_id INTEGER NOT NULL,
            title TEXT NOT NULL,
            amount INTEGER NOT NULL,
            note TEXT NOT NULL DEFAULT '',
            created_at TEXT NOT NULL,
            FOREIGN KEY(person_id) REFERENCES people(id) ON DELETE CASCADE
          )
        ''');
        await db.execute('''
          CREATE TABLE payments (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            debt_id INTEGER NOT NULL,
            amount INTEGER NOT NULL,
            note TEXT NOT NULL DEFAULT '',
            paid_at TEXT NOT NULL,
            FOREIGN KEY(debt_id) REFERENCES debts(id) ON DELETE CASCADE
          )
        ''');
        await _createIndexes(db);
        await _createMeta(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) await _createIndexes(db);
        if (oldVersion < 3) await _createMeta(db);
        if (oldVersion < 4) {
          await db.execute(
              "ALTER TABLE debts ADD COLUMN sync_id TEXT NOT NULL DEFAULT ''");
          final rows = await db.query('debts', columns: ['id', 'sync_id']);
          for (final r in rows) {
            final current = (r['sync_id'] as String?) ?? '';
            if (current.trim().isEmpty) {
              await db.update(
                'debts',
                {'sync_id': generateSyncId()},
                where: 'id = ?',
                whereArgs: [r['id']],
              );
            }
          }
          await db.execute(
              'CREATE UNIQUE INDEX IF NOT EXISTS idx_debts_sync_id ON debts(sync_id)');
        }
      },
    );
  }

  Future<void> _createMeta(DatabaseExecutor db) async {
    await db.execute(
        'CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
  }

  Future<void> _createIndexes(DatabaseExecutor db) async {
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_debts_person ON debts(person_id)');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_payments_debt ON payments(debt_id)');
    await db.execute(
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_debts_sync_id ON debts(sync_id)');
  }

  Future<int> _findOrCreatePerson(
      DatabaseExecutor txn, String name, String phone) async {
    final n = name.trim();
    final ph = toLatinDigits(phone).trim();

    final exact = await txn.query(
      'people',
      where: 'name = ? AND phone = ?',
      whereArgs: [n, ph],
      limit: 1,
    );
    if (exact.isNotEmpty) return exact.first['id'] as int;

    // إذا كان الاسم موجودًا مسبقًا، نحدّث هاتفه إذا كان فارغًا أو جديدًا لتجنب تكرار الحساب
    final byName = await txn.query(
      'people',
      where: 'name = ?',
      whereArgs: [n],
      limit: 1,
    );
    if (byName.isNotEmpty) {
      final personId = byName.first['id'] as int;
      final existingPhone = ((byName.first['phone'] as String?) ?? '').trim();
      if (ph.isNotEmpty && existingPhone != ph) {
        await txn.update(
          'people',
          {'phone': ph},
          where: 'id = ?',
          whereArgs: [personId],
        );
      }
      return personId;
    }

    return txn.insert('people', {
      'name': n,
      'phone': ph,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  Future<void> _removeOrphanPeople(DatabaseExecutor txn) async {
    await txn.execute(
        'DELETE FROM people WHERE id NOT IN (SELECT DISTINCT person_id FROM debts)');
  }

  Future<int> _paidSum(DatabaseExecutor txn, int debtId) async {
    final r = await txn.rawQuery(
        'SELECT COALESCE(SUM(amount), 0) AS s FROM payments WHERE debt_id = ?',
        [debtId]);
    return (r.first['s'] as num).round();
  }

  // ---------------- الديون والأشخاص ----------------

  Future<List<Debt>> getDebts() async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT debts.id, debts.sync_id, debts.person_id, debts.title, debts.amount, debts.note,
             debts.created_at, people.name AS person_name, people.phone AS phone,
             COALESCE((SELECT SUM(payments.amount) FROM payments
                       WHERE payments.debt_id = debts.id), 0) AS paid
      FROM debts
      INNER JOIN people ON people.id = debts.person_id
      ORDER BY debts.id DESC
    ''');
    return rows.map(Debt.fromMap).toList();
  }

  Future<void> addDebt({
    required String personName,
    required String phone,
    required String title,
    required int amount,
    required String note,
  }) async {
    if (amount <= 0) throw const AppException('أدخل مبلغًا صحيحًا');
    final db = await database;
    await db.transaction((txn) async {
      final personId = await _findOrCreatePerson(txn, personName, phone);
      await txn.insert('debts', {
        'sync_id': generateSyncId(),
        'person_id': personId,
        'title': title.trim(),
        'amount': amount,
        'note': note.trim(),
        'created_at': DateTime.now().toIso8601String(),
      });
    });
    _changed();
  }

  Future<void> updateDebt({
    required int id,
    required String personName,
    required String phone,
    required String title,
    required int amount,
    required String note,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      final paid = await _paidSum(txn, id);
      if (amount <= 0) throw const AppException('أدخل مبلغًا صحيحًا');
      if (amount < paid) {
        throw AppException('المبلغ أقل من المسدّد سابقًا (${money(paid)})');
      }
      final personId = await _findOrCreatePerson(txn, personName, phone);
      await txn.update(
        'debts',
        {
          'person_id': personId,
          'title': title.trim(),
          'amount': amount,
          'note': note.trim(),
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      await _removeOrphanPeople(txn);
    });
    _changed();
  }

  Future<void> updatePerson({
    required int personId,
    required String name,
    required String phone,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) throw const AppException('اسم الشخص مطلوب');
    final trimmedPhone = toLatinDigits(phone).trim();
    final db = await database;
    await db.update(
      'people',
      {
        'name': trimmedName,
        'phone': trimmedPhone,
      },
      where: 'id = ?',
      whereArgs: [personId],
    );
    _changed();
  }

  Future<void> deleteDebt(int id) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('payments', where: 'debt_id = ?', whereArgs: [id]);
      await txn.delete('debts', where: 'id = ?', whereArgs: [id]);
      await _removeOrphanPeople(txn);
    });
    _changed();
  }

  /// يحذف الشخص مع كل ديونه ودفعاته.
  Future<void> deletePerson(int personId) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.execute(
        'DELETE FROM payments WHERE debt_id IN '
        '(SELECT id FROM debts WHERE person_id = ?)',
        [personId],
      );
      await txn.delete('debts', where: 'person_id = ?', whereArgs: [personId]);
      await txn.delete('people', where: 'id = ?', whereArgs: [personId]);
    });
    _changed();
  }

  // ---------------- الدفعات ----------------

  Future<List<Payment>> getPayments(int debtId) async {
    final db = await database;
    final rows = await db.query(
      'payments',
      where: 'debt_id = ?',
      whereArgs: [debtId],
      orderBy: 'id DESC',
    );
    return rows.map(Payment.fromMap).toList();
  }

  Future<void> addPayment({
    required int debtId,
    required int amount,
    required String note,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query('debts',
          columns: ['amount'], where: 'id = ?', whereArgs: [debtId]);
      if (rows.isEmpty) throw const AppException('هذا الدين لم يعد موجودًا');
      final total = (rows.first['amount'] as num).round();
      final remaining = total - await _paidSum(txn, debtId);
      if (amount <= 0) throw const AppException('أدخل مبلغًا صحيحًا');
      if (amount > remaining) {
        throw const AppException('الدفعة أكبر من المبلغ المتبقي');
      }
      await txn.insert('payments', {
        'debt_id': debtId,
        'amount': amount,
        'note': note.trim(),
        'paid_at': DateTime.now().toIso8601String(),
      });
    });
    _changed();
  }

  /// دفعة على حساب الشخص كله: تُوزَّع على أقدم الديون غير المسدّدة أولًا.
  Future<void> payPerson({
    required int personId,
    required int amount,
    required String note,
  }) async {
    if (amount <= 0) throw const AppException('أدخل مبلغًا صحيحًا');
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.rawQuery('''
        SELECT debts.id, debts.amount,
               COALESCE((SELECT SUM(payments.amount) FROM payments
                         WHERE payments.debt_id = debts.id), 0) AS paid
        FROM debts WHERE debts.person_id = ? ORDER BY debts.id ASC
      ''', [personId]);

      var totalRemaining = 0;
      for (final r in rows) {
        final rem = (r['amount'] as num).round() - (r['paid'] as num).round();
        if (rem > 0) totalRemaining += rem;
      }
      if (amount > totalRemaining) {
        throw const AppException('الدفعة أكبر من إجمالي المتبقي');
      }

      var left = amount;
      final now = DateTime.now().toIso8601String();
      for (final r in rows) {
        if (left <= 0) break;
        final rem = (r['amount'] as num).round() - (r['paid'] as num).round();
        if (rem <= 0) continue;
        final part = left < rem ? left : rem;
        await txn.insert('payments', {
          'debt_id': r['id'],
          'amount': part,
          'note': note.trim(),
          'paid_at': now,
        });
        left -= part;
      }
    });
    _changed();
  }

  Future<void> deletePayment(int id) async {
    final db = await database;
    await db.delete('payments', where: 'id = ?', whereArgs: [id]);
    _changed();
  }

  // ---------------- النسخ الاحتياطي ----------------

  Future<String?> getMeta(String key) async {
    final db = await database;
    final r =
        await db.query('meta', where: 'key = ?', whereArgs: [key], limit: 1);
    return r.isEmpty ? null : r.first['value'] as String;
  }

  Future<int> debtCount() async {
    final db = await database;
    final r = await db.rawQuery('SELECT COUNT(*) AS c FROM debts');
    return (r.first['c'] as num).round();
  }

  Future<void> setMeta(String key, String value) async {
    final db = await database;
    await db.insert('meta', {'key': key, 'value': value},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// كل البيانات كقائمة ديون، كل دين معه دفعاته ومعرّف مزامنة ثابت.
  Future<List>> exportAll() async {
    final db = await database;
    final debts = await getDebts();
    final payRows = await db.query('payments', orderBy: 'id ASC');
    final byDebt = <int, List>>{};
    for (final r in payRows) {
      (byDebt[r['debt_id'] as int] ??= []).add({
        'amount': (r['amount'] as num).round(),
        'note': r['note'],
        'paid_at': r['paid_at'],
      });
    }
    return [
      for (final d in debts)
        {
          'sync_id': d.syncId,
          'person_name': d.personName,
          'phone': d.phone,
          'title': d.title,
          'amount': d.amount,
          'note': d.note,
          'created_at': d.createdAt.toIso8601String(),
          'payments': byDebt[d.id] ?? >[],
        }
    ];
  }

  /// يستبدل كل البيانات المحلية بالنسخة القادمة من السحابة.
  Future<void> replaceAll(List> items,
      {required String uid}) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('payments');
      await txn.delete('debts');
      await txn.delete('people');
      final sorted = [...items]..sort(
          (a, b) => '${a['created_at']}'.compareTo('${b['created_at']}'));
      for (final m in sorted) {
        final rawSyncId = (m['sync_id'] as String?)?.trim();
        final syncId = (rawSyncId != null && rawSyncId.isNotEmpty)
            ? rawSyncId
            : generateSyncId();
        final personId = await _findOrCreatePerson(
            txn, m['person_name'] as String, (m['phone'] as String?) ?? '');
        final debtId = await txn.insert('debts', {
          'sync_id': syncId,
          'person_id': personId,
          'title': m['title'] as String,
          'amount': (m['amount'] as num).round(),
          'note': (m['note'] as String?) ?? '',
          'created_at': m['created_at'] as String,
        });
        final pays = (m['payments'] as List?) ?? const [];
        for (final raw in pays) {
          final pm = Map<String, dynamic>.from(raw as Map);
          await txn.insert('payments', {
            'debt_id': debtId,
            'amount': (pm['amount'] as num).round(),
            'note': (pm['note'] as String?) ?? '',
            'paid_at': pm['paid_at'] as String,
          });
        }
      }
      await txn.insert('meta', {'key': 'synced_uid', 'value': uid},
          conflictAlgorithm: ConflictAlgorithm.replace);
    });
    changes.value++;
  }
}

// ===================== services/backup_service.dart =====================
/// تسجيل الدخول + نسخ احتياطي واسترجاع عبر Firestore.
class BackupService extends ChangeNotifier {
  BackupService._();
  static final BackupService instance = BackupService._();

  static const _timeout = Duration(seconds: 25);

  bool ready = false; // هل Firebase مُعدّ؟
  bool busy = false;
  bool needsChoice = false; // يوجد بيانات محلية وسحابية معًا
  String? status;
  DateTime? lastBackup;

  /// يزداد بعد الاسترجاع لتحديث الشاشة الرئيسية.
  final ValueNotifier<int> dataVersion = ValueNotifier<int>(0);

  Timer? _timer;
  Future<void>? _inflight;

  User? get user => ready ? FirebaseAuth.instance.currentUser : null;

  Future<void> init() async {
    try {
      await Firebase.initializeApp(
          options: DefaultFirebaseOptions.currentPlatform);
      ready = true;
      DebtDatabase.onChanged = scheduleBackup;
      FirebaseAuth.instance.authStateChanges().listen((_) {
        unawaited(_evaluate());
      });
    } catch (_) {
      ready = false; // التطبيق يعمل محليًا بدون الحساب
    }
  }

  CollectionReference> _col(String uid) =>
      FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .collection('debts');

  // ---------------- الحساب ----------------

  Future<void> signInWithGoogle() async {
    if (!ready) {
      throw const AppException('الربط غير مفعّل بعد (إعداد Firebase).');
    }
    try {
      await FirebaseAuth.instance.signInWithProvider(GoogleAuthProvider());
    } on FirebaseAuthException catch (e) {
      if (e.code.contains('cancel')) return;
      throw AppException('تعذر تسجيل الدخول (${e.code})');
    }
  }

  Future<void> signOut() async {
    _timer?.cancel();
    needsChoice = false;
    status = null;
    await FirebaseAuth.instance.signOut();
    notifyListeners();
  }

  Future<void> _run(Future<void> Function() action,
      {bool rethrowErrors = true}) async {
    if (_inflight != null) {
      await _inflight;
      return;
    }

    final completer = Completer<void>();
    _inflight = completer.future;
    busy = true;
    status = null;
    notifyListeners();

    try {
      await action();
      if (!completer.isCompleted) completer.complete();
    } on TimeoutException {
      const err = AppException('تعذر الاتصال بالإنترنت، حاول لاحقًا.');
      status = err.message;
      if (!completer.isCompleted) completer.complete();
      if (rethrowErrors) throw err;
    } on FirebaseException catch (e) {
      final err = AppException('خطأ في الاتصال بالسحابة (${e.code})');
      status = err.message;
      if (!completer.isCompleted) completer.complete();
      if (rethrowErrors) throw err;
    } catch (e) {
      status = errorText(e);
      if (!completer.isCompleted) completer.complete();
      if (rethrowErrors) rethrow;
    } finally {
      busy = false;
      _inflight = null;
      notifyListeners();
    }
  }

  /// بعد تسجيل الدخول: يقرر هل يرفع أو يسترجع أو يسأل المستخدم.
  Future<void> _evaluate() async {
    final u = user;
    needsChoice = false;
    if (u == null) {
      notifyListeners();
      return;
    }

    await _run(() async {
      final currentUser = user;
      if (currentUser == null) return;
      final synced = await DebtDatabase.instance.getMeta('synced_uid');
      if (synced != currentUser.uid) {
        final cloud =
            await _col(currentUser.uid).limit(1).get().timeout(_timeout);
        final local = await DebtDatabase.instance.debtCount();
        if (cloud.docs.isEmpty) {
          await _doBackup();
        } else if (local == 0) {
          await _doRestore();
        } else {
          needsChoice = true;
        }
      }
    }, rethrowErrors: false);
  }

  // ---------------- النسخ والاسترجاع ----------------

  Future<void> backupNow() => _run(_doBackup, rethrowErrors: true);
  Future<void> restore() => _run(_doRestore, rethrowErrors: true);

  Future<void> _doBackup() async {
    final u = user;
    if (u == null) throw const AppException('سجّل الدخول أولًا.');
    final data = await DebtDatabase.instance.exportAll();
    final col = _col(u.uid);
    final existing = await col.get().timeout(_timeout);

    final keep = <String>{
      for (final m in data) '${m['sync_id']}',
      for (final m in data) '${m['id']}',
    };

    final ops = <void Function(WriteBatch)>[];
    for (final doc in existing.docs) {
      if (!keep.contains(doc.id)) ops.add((b) => b.delete(doc.reference));
    }
    for (final m in data) {
      final docId = '${m['sync_id']}';
      ops.add((b) => b.set(col.doc(docId), m));
    }
    for (var i = 0; i < ops.length; i += 400) {
      final batch = FirebaseFirestore.instance.batch();
      for (final op in ops.skip(i).take(400)) {
        op(batch);
      }
      await batch.commit().timeout(_timeout);
    }
    await DebtDatabase.instance.setMeta('synced_uid', u.uid);
    needsChoice = false;
    lastBackup = DateTime.now();
  }

  Future<void> _doRestore() async {
    final u = user;
    if (u == null) throw const AppException('سجّل الدخول أولًا.');
    final snap = await _col(u.uid).get().timeout(_timeout);
    if (snap.docs.isEmpty) {
      throw const AppException('لا توجد نسخة احتياطية في السحابة.');
    }
    final items = snap.docs.map((d) {
      final map = Map<String, dynamic>.from(d.data());
      map.putIfAbsent('sync_id', () => d.id);
      return map;
    }).toList();
    await DebtDatabase.instance.replaceAll(items, uid: u.uid);
    needsChoice = false;
    lastBackup = DateTime.now();
    dataVersion.value++;
  }

  /// نسخ تلقائي بعد 3 ثوانٍ من آخر تعديل (فقط إذا كان الحساب متزامنًا).
  void scheduleBackup() {
    final u = user;
    if (u == null || needsChoice) return;
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 3), () async {
      try {
        final synced = await DebtDatabase.instance.getMeta('synced_uid');
        if (synced != user?.uid) return;
        await _run(_doBackup, rethrowErrors: false);
      } catch (_) {}
    });
  }
}

// ===================== widgets/balance_card.dart =====================
class BalanceCard extends StatelessWidget {
  final DebtSummary summary;
  final String title;
  const BalanceCard(
      {super.key,
      required this.summary,
      this.title = 'إجمالي المبالغ المسجلة'});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF1769E0), Color(0xFF4596F5)],
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
        ),
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: brandBlue.withAlpha(46),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.account_balance_wallet_outlined,
                  color: Colors.white70),
              const SizedBox(width: 8),
              Text(title,
                  style: const TextStyle(color: Colors.white70, fontSize: 14)),
            ],
          ),
          const SizedBox(height: 8),
          Text(money(summary.total),
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 28,
                  fontWeight: FontWeight.w900)),
          const SizedBox(height: 22),
          Row(
            children: [
              Expanded(child: _item('المتبقي', money(summary.remaining))),
              Container(width: 1, height: 42, color: Colors.white30),
              Expanded(child: _item('المسدّد', money(summary.paid))),
            ],
          ),
        ],
      ),
    );
  }

  Widget _item(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 5),
            Text(value,
                style: const TextStyle(
                    color: Colors.white, fontWeight: FontWeight.w800)),
          ],
        ),
      );
}

// ===================== widgets/debt_item_card.dart =====================
enum DebtMenuAction { history, edit, delete }

/// بطاقة دين واحد (مبلغ واحد على حدة) داخل حساب الشخص.
class DebtItemCard extends StatelessWidget {
  final Debt debt;
  final VoidCallback onPay;
  final ValueChanged<DebtMenuAction> onMenu;

  const DebtItemCard({
    super.key,
    required this.debt,
    required this.onPay,
    required this.onMenu,
  });

  @override
  Widget build(BuildContext context) {
    final settled = debt.settled;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: cardBorder),
      ),
      child: Column(
        children: [
          Row(
            children: [
              CircleAvatar(
                backgroundColor: const Color(0xFFEAF1FF),
                foregroundColor: brandBlue,
                child: const Icon(Icons.receipt_long_outlined, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(debt.title,
                        style: const TextStyle(
                            fontWeight: FontWeight.w800, fontSize: 16)),
                    const SizedBox(height: 3),
                    Text(formatDate(debt.createdAt),
                        style: const TextStyle(
                            color: Colors.black45, fontSize: 12)),
                  ],
                ),
              ),
              PopupMenuButton<DebtMenuAction>(
                onSelected: onMenu,
                itemBuilder: (_) => const [
                  PopupMenuItem(
                      value: DebtMenuAction.history,
                      child: Text('سجل الدفعات')),
                  PopupMenuItem(
                      value: DebtMenuAction.edit, child: Text('تعديل الدين')),
                  PopupMenuItem(
                      value: DebtMenuAction.delete, child: Text('حذف الدين')),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(child: _col('المبلغ', money(debt.amount))),
              Expanded(child: _col('المسدّد', money(debt.paid))),
              Expanded(
                child: _col('المتبقي', money(debt.remaining),
                    color: settled ? green : red),
              ),
            ],
          ),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: LinearProgressIndicator(
              value: debt.progress,
              minHeight: 6,
              backgroundColor: const Color(0xFFEAF0F7),
              color: settled ? green : brandBlue,
            ),
          ),
          if (debt.note.isNotEmpty) ...[
            const SizedBox(height: 10),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text('ملاحظة: ${debt.note}',
                  style: const TextStyle(color: Colors.black54)),
            ),
          ],
          if (!settled) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: onPay,
                icon: const Icon(Icons.payments_outlined),
                label: const Text('تسديد من هذا الدين فقط'),
              ),
            ),
          ] else ...[
            const SizedBox(height: 10),
            const Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text('تم تسديد هذا الدين بالكامل',
                  style: TextStyle(color: green, fontWeight: FontWeight.w700)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _col(String label, String value, {Color? color}) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: const TextStyle(color: Colors.black54, fontSize: 12)),
          const SizedBox(height: 5),
          Text(value,
              style: TextStyle(
                  color: color ?? ink,
                  fontWeight: FontWeight.w800,
                  fontSize: 13)),
        ],
      );
}

// ===================== widgets/person_card.dart =====================
/// بطاقة شخص في القائمة الرئيسية: إجمالي دينه كله.
class PersonCard extends StatelessWidget {
  final PersonAccount account;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  const PersonCard({
    super.key,
    required this.account,
    required this.onTap,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final settled = account.settled;
    final initial =
        account.name.isNotEmpty ? account.name.characters.first : '؟';

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: cardBorder),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Row(
                children: [
                  CircleAvatar(
                    backgroundColor: const Color(0xFFEAF1FF),
                    foregroundColor: brandBlue,
                    child: Text(initial,
                        style: const TextStyle(fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(account.name,
                            style: const TextStyle(
                                fontWeight: FontWeight.w800, fontSize: 16)),
                        const SizedBox(height: 3),
                        Text('${account.debts.length} دين',
                            style: const TextStyle(color: Colors.black54)),
                        if (account.phone.isNotEmpty)
                          Directionality(
                            textDirection: TextDirection.ltr,
                            child: Text(account.phone,
                                style: const TextStyle(
                                    color: Colors.black45, fontSize: 12)),
                          ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    onSelected: (_) => onDelete(),
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                          value: 'delete',
                          child: Text('حذف الشخص وكل ديونه')),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(child: _col('إجمالي الدين', money(account.total))),
                  Expanded(child: _col('المسدّد', money(account.paid))),
                  Expanded(
                    child: _col('المتبقي', money(account.remaining),
                        color: settled ? green : red),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: LinearProgressIndicator(
                  value: account.progress,
                  minHeight: 6,
                  backgroundColor: const Color(0xFFEAF0F7),
                  color: settled ? green : brandBlue,
                ),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                    settled
                        ? 'مسدّد بالكامل'
                        : 'اضغط لإضافة دين أو تسديد دفعة',
                    style: TextStyle(
                        color: settled ? green : Colors.black45,
                        fontSize: 12)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _col(String label, String value, {Color? color}) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: const TextStyle(color: Colors.black54, fontSize: 12)),
          const SizedBox(height: 5),
          Text(value,
              style: TextStyle(
                  color: color ?? ink,
                  fontWeight: FontWeight.w800,
                  fontSize: 13)),
        ],
      );
}

// ===================== widgets/person_edit_dialog.dart =====================
class PersonEditDialog extends StatefulWidget {
  final int personId;
  final String initialName;
  final String initialPhone;

  const PersonEditDialog({
    super.key,
    required this.personId,
    required this.initialName,
    required this.initialPhone,
  });

  @override
  State<PersonEditDialog> createState() => _PersonEditDialogState();
}

class _PersonEditDialogState extends State<PersonEditDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _phone;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.initialName);
    _phone = TextEditingController(text: widget.initialPhone);
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await DebtDatabase.instance.updatePerson(
        personId: widget.personId,
        name: _name.text,
        phone: _phone.text,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = errorText(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('تعديل بيانات الشخص',
          style: TextStyle(fontWeight: FontWeight.w800)),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'اسم الشخص *'),
              validator: (v) =>
                  v == null || v.trim().isEmpty ? 'هذا الحقل مطلوب' : null,
            ),
            const SizedBox(height: 10),
            TextFormField(
              controller: _phone,
              decoration: const InputDecoration(labelText: 'رقم الهاتف'),
              keyboardType: TextInputType.phone,
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(_error!, style: const TextStyle(color: red)),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: const Text('حفظ'),
        ),
      ],
    );
  }
}

// ===================== widgets/debt_dialog.dart =====================
/// حوار إضافة دين جديد، أو تعديل دين موجود إذا مُرّر [debt].
class DebtDialog extends StatefulWidget {
  final Debt? debt;

  /// لتعبئة اسم/هاتف الشخص مسبقًا عند إضافة دين جديد عليه.
  final String? presetName;
  final String? presetPhone;
  const DebtDialog(
      {super.key, this.debt, this.presetName, this.presetPhone});

  @override
  State<DebtDialog> createState() => _DebtDialogState();
}

class _DebtDialogState extends State<DebtDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _person;
  late final TextEditingController _phone;
  late final TextEditingController _title;
  late final TextEditingController _amount;
  late final TextEditingController _note;
  bool _saving = false;
  String? _error;

  bool get _isEdit => widget.debt != null;

  @override
  void initState() {
    super.initState();
    final d = widget.debt;
    _person =
        TextEditingController(text: d?.personName ?? widget.presetName ?? '');
    _phone = TextEditingController(text: d?.phone ?? widget.presetPhone ?? '');
    _title = TextEditingController(text: d?.title ?? '');
    _amount = TextEditingController(text: d?.amount.toString() ?? '');
    _note = TextEditingController(text: d?.note ?? '');
  }

  @override
  void dispose() {
    _person.dispose();
    _phone.dispose();
    _title.dispose();
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  String? _required(String? v) =>
      v == null || v.trim().isEmpty ? 'هذا الحقل مطلوب' : null;

  String? _validateAmount(String? v) {
    if (v == null || v.trim().isEmpty) return 'أدخل المبلغ';
    final amount = parseAmount(v);
    if (amount == null || amount <= 0) return 'أدخل مبلغًا صحيحًا (أرقام فقط)';
    final paid = widget.debt?.paid ?? 0;
    if (amount < paid) return 'أقل من المسدّد (${money(paid)})';
    return null;
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final amount = parseAmount(_amount.text)!;
      final phone = toLatinDigits(_phone.text);
      if (_isEdit) {
        await DebtDatabase.instance.updateDebt(
          id: widget.debt!.id,
          personName: _person.text,
          phone: phone,
          title: _title.text,
          amount: amount,
          note: _note.text,
        );
      } else {
        await DebtDatabase.instance.addDebt(
          personName: _person.text,
          phone: phone,
          title: _title.text,
          amount: amount,
          note: _note.text,
        );
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = errorText(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(_isEdit ? 'تعديل الدين' : 'إضافة دين جديد',
          style: const TextStyle(fontWeight: FontWeight.w800)),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _person,
                decoration: const InputDecoration(labelText: 'اسم الشخص *'),
                validator: _required,
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _phone,
                decoration: const InputDecoration(labelText: 'رقم الهاتف'),
                keyboardType: TextInputType.phone,
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _title,
                decoration:
                    const InputDecoration(labelText: 'سبب الدين / الوصف *'),
                validator: _required,
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _amount,
                decoration: const InputDecoration(
                    labelText: 'المبلغ بالدينار العراقي *',
                    prefixText: 'د.ع '),
                keyboardType: TextInputType.number,
                validator: _validateAmount,
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _note,
                decoration:
                    const InputDecoration(labelText: 'ملاحظات (اختياري)'),
                maxLines: 2,
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(_error!, style: const TextStyle(color: red)),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('إلغاء'),
        ),
        FilledButton.icon(
          onPressed: _saving ? null : _save,
          icon: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.save_outlined),
          label: Text(_isEdit ? 'حفظ التعديل' : 'حفظ الدين'),
        ),
      ],
    );
  }
}

// ===================== widgets/payment_dialog.dart =====================
/// حوار دفعة عام: يُستخدم لدين واحد أو لحساب شخص كامل.
class PaymentDialog extends StatefulWidget {
  final int remaining;
  final Future<void> Function(int amount, String note) onSave;
  final String title;
  final String? helper;

  const PaymentDialog({
    super.key,
    required this.remaining,
    required this.onSave,
    this.title = 'تسجيل دفعة',
    this.helper,
  });

  @override
  State<PaymentDialog> createState() => _PaymentDialogState();
}

class _PaymentDialogState extends State<PaymentDialog> {
  final _formKey = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _note = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  String? _validate(String? v) {
    final entered = parseAmount(v);
    if (entered == null || entered <= 0) return 'أدخل مبلغًا صحيحًا (أرقام فقط)';
    if (entered > widget.remaining) return 'الدفعة أكبر من المبلغ المتبقي';
    return null;
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(parseAmount(_amount.text)!, _note.text);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = errorText(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title,
          style: const TextStyle(fontWeight: FontWeight.w800)),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('المتبقي: ${money(widget.remaining)}',
                        style: const TextStyle(
                            color: brandBlue, fontWeight: FontWeight.w800)),
                  ),
                  TextButton(
                    onPressed: _saving
                        ? null
                        : () => _amount.text = widget.remaining.toString(),
                    child: const Text('المبلغ كاملًا'),
                  ),
                ],
              ),
              if (widget.helper != null)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(widget.helper!,
                      style:
                          const TextStyle(color: Colors.black54, fontSize: 12)),
                ),
              const SizedBox(height: 8),
              TextFormField(
                controller: _amount,
                autofocus: true,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                    labelText: 'مبلغ الدفعة *', prefixText: 'د.ع '),
                validator: _validate,
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _note,
                decoration:
                    const InputDecoration(labelText: 'ملاحظة (اختياري)'),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(_error!, style: const TextStyle(color: red)),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white),
                )
              : const Text('حفظ الدفعة'),
        ),
      ],
    );
  }
}

// ===================== widgets/payment_history_sheet.dart =====================
class PaymentHistorySheet extends StatefulWidget {
  final Debt debt;
  const PaymentHistorySheet({super.key, required this.debt});

  @override
  State<PaymentHistorySheet> createState() => _PaymentHistorySheetState();
}

class _PaymentHistorySheetState extends State<PaymentHistorySheet> {
  List<Payment> _payments = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await DebtDatabase.instance.getPayments(widget.debt.id);
      if (!mounted) return;
      setState(() {
        _payments = rows;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = errorText(e);
      });
    }
  }

  Future<void> _delete(Payment payment) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حذف الدفعة؟'),
        content: Text('سيتم حذف دفعة بمبلغ ${money(payment.amount)}.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    try {
      await DebtDatabase.instance.deletePayment(payment.id);
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(errorText(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('دفعات ${widget.debt.personName}',
                style:
                    const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
            const SizedBox(height: 12),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Center(child: Text(_error!)),
              )
            else if (_payments.isEmpty)
              const Padding(
                padding: EdgeInsets.all(20),
                child: Center(child: Text('لا توجد دفعات مسجلة بعد.')),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: _payments.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final pay = _payments[i];
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const CircleAvatar(
                        backgroundColor: Color(0xFFE4F6EF),
                        child: Icon(Icons.check, color: green),
                      ),
                      title: Text(money(pay.amount)),
                      subtitle: Text([
                        formatDate(pay.paidAt),
                        if (pay.note.isNotEmpty) pay.note,
                      ].join(' • ')),
                      trailing: IconButton(
                        tooltip: 'حذف الدفعة',
                        icon: const Icon(Icons.delete_outline, color: red),
                        onPressed: () => _delete(pay),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ===================== widgets/account_sheet.dart =====================
class AccountSheet extends StatelessWidget {
  const AccountSheet({super.key});

  Future<void> _do(BuildContext context, Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(errorText(e))));
    }
  }

  Future<bool> _confirm(BuildContext context, String title, String body) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('متابعة')),
        ],
      ),
    );
    return yes == true;
  }

  @override
  Widget build(BuildContext context) {
    final svc = BackupService.instance;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: ListenableBuilder(
          listenable: svc,
          builder: (context, _) {
            final user = svc.user;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('الحساب والنسخ الاحتياطي',
                    style:
                        TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                const SizedBox(height: 14),
                if (!svc.ready)
                  const Text(
                      'الربط غير مفعّل بعد. أكمل إعداد Firebase (الأمر flutterfire configure) ثم أعد تشغيل التطبيق.',
                      style: TextStyle(color: Colors.black54))
                else if (user == null) ...[
                  const Text(
                      'سجّل الدخول لحفظ ديونك في السحابة واسترجاعها على أي هاتف.',
                      style: TextStyle(color: Colors.black54)),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: svc.busy
                          ? null
                          : () => _do(context, svc.signInWithGoogle),
                      icon: const Icon(Icons.login),
                      label: const Text('تسجيل الدخول بحساب Google'),
                    ),
                  ),
                ] else ...[
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading:
                        const CircleAvatar(child: Icon(Icons.person_outline)),
                    title: Text(user.email ?? user.displayName ?? 'حسابي'),
                    subtitle: Text(svc.needsChoice
                        ? 'يلزم اختيار مصدر البيانات'
                        : 'النسخ التلقائي مفعّل'),
                  ),
                  if (svc.needsChoice) ...[
                    const Text(
                        'وجدنا ديونًا على هذا الهاتف وأخرى محفوظة في حسابك. اختر أيهما تعتمد:',
                        style: TextStyle(color: Colors.black54)),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: svc.busy
                            ? null
                            : () async {
                                final ok = await _confirm(
                                    context,
                                    'استرجاع من السحابة؟',
                                    'سيتم استبدال الديون الموجودة على هذا الهاتف بنسخة الحساب.');
                                if (ok && context.mounted) {
                                  await _do(context, svc.restore);
                                }
                              },
                        child: const Text('استرجاع من السحابة'),
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton(
                        onPressed: svc.busy
                            ? null
                            : () async {
                                final ok = await _confirm(
                                    context,
                                    'رفع ديون هذا الهاتف؟',
                                    'سيتم استبدال النسخة المحفوظة في حسابك بديون هذا الهاتف.');
                                if (ok && context.mounted) {
                                  await _do(context, svc.backupNow);
                                }
                              },
                        child: const Text('رفع ديون هذا الهاتف'),
                      ),
                    ),
                  ] else ...[
                    if (svc.lastBackup != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(
                            'آخر نسخة: ${formatTime24(svc.lastBackup!)}',
                            style: const TextStyle(color: green)),
                      ),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: svc.busy
                                ? null
                                : () => _do(context, svc.backupNow),
                            icon: const Icon(Icons.cloud_upload_outlined),
                            label: const Text('نسخ الآن'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: svc.busy
                                ? null
                                : () async {
                                    final ok = await _confirm(
                                        context,
                                        'استرجاع من السحابة؟',
                                        'سيتم استبدال الديون على هذا الهاتف بنسخة الحساب.');
                                    if (ok && context.mounted) {
                                      await _do(context, svc.restore);
                                    }
                                  },
                            icon: const Icon(Icons.cloud_download_outlined),
                            label: const Text('استرجاع'),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (svc.busy)
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: LinearProgressIndicator(),
                    ),
                  if (svc.status != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(svc.status!,
                          style: const TextStyle(color: red)),
                    ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: svc.busy ? null : () => _do(context, svc.signOut),
                    child: const Text('تسجيل الخروج'),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

// ===================== screens/person_page.dart =====================
/// حساب شخص: الإجمالي + زر أحمر لإضافة دين + زر أخضر للتسديد + كل مبلغ على حدة.
class PersonPage extends StatefulWidget {
  final int personId;
  const PersonPage({super.key, required this.personId});

  @override
  State<PersonPage> createState() => _PersonPageState();
}

class _PersonPageState extends State<PersonPage> {
  List<Debt> _debts = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    DebtDatabase.changes.addListener(_onDbChange);
    _refresh();
  }

  void _onDbChange() {
    if (mounted) unawaited(_refresh());
  }

  @override
  void dispose() {
    DebtDatabase.changes.removeListener(_onDbChange);
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final all = await DebtDatabase.instance.getDebts();
      final mine = all.where((d) => d.personId == widget.personId).toList();
      if (!mounted) return;
      if (mine.isEmpty) {
        Navigator.pop(context); // لم يبقَ للشخص أي دين
        return;
      }
      setState(() {
        _debts = mine;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = errorText(e);
      });
    }
  }

  void _toast(Object e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(errorText(e))));
  }

  Future<void> _editPerson() async {
    final first = _debts.first;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => PersonEditDialog(
        personId: widget.personId,
        initialName: first.personName,
        initialPhone: first.phone,
      ),
    );
    if (ok == true) await _refresh();
  }

  Future<void> _addDebt() async {
    final first = _debts.first;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) =>
          DebtDialog(presetName: first.personName, presetPhone: first.phone),
    );
    if (ok == true) await _refresh();
  }

  Future<void> _payPerson() async {
    final summary = DebtSummary.from(_debts);
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => PaymentDialog(
        title: 'تسديد دفعة',
        remaining: summary.remaining,
        helper: 'تُوزَّع الدفعة على أقدم الديون أولًا.',
        onSave: (amount, note) => DebtDatabase.instance
            .payPerson(personId: widget.personId, amount: amount, note: note),
      ),
    );
    if (ok == true) await _refresh();
  }

  Future<void> _payDebt(Debt debt) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => PaymentDialog(
        remaining: debt.remaining,
        onSave: (amount, note) => DebtDatabase.instance
            .addPayment(debtId: debt.id, amount: amount, note: note),
      ),
    );
    if (ok == true) await _refresh();
  }

  Future<void> _editDebt(Debt debt) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => DebtDialog(debt: debt),
    );
    if (ok == true) await _refresh();
  }

  Future<void> _history(Debt debt) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => PaymentHistorySheet(debt: debt),
    );
    if (mounted) await _refresh();
  }

  Future<bool> _confirm(String title, String body, String action) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: red),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return yes == true;
  }

  Future<void> _deleteDebt(Debt debt) async {
    if (!await _confirm('حذف هذا الدين؟',
        'سيتم حذف الدين والدفعات المرتبطة به نهائيًا.', 'حذف')) {
      return;
    }
    try {
      await DebtDatabase.instance.deleteDebt(debt.id);
      await _refresh();
    } catch (e) {
      _toast(e);
    }
  }

  Future<void> _deletePerson() async {
    if (!await _confirm(
        'حذف ${_debts.first.personName}؟',
        'سيتم حذف الشخص وجميع ديونه (${_debts.length}) ودفعاتها نهائيًا، ولا يمكن التراجع.',
        'حذف الشخص')) {
      return;
    }
    try {
      await DebtDatabase.instance.deletePerson(widget.personId);
      await _refresh();
    } catch (e) {
      _toast(e);
    }
  }

  void _onMenu(Debt debt, DebtMenuAction action) {
    switch (action) {
      case DebtMenuAction.history:
        unawaited(_history(debt));
      case DebtMenuAction.edit:
        unawaited(_editDebt(debt));
      case DebtMenuAction.delete:
        unawaited(_deleteDebt(debt));
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = _debts.isNotEmpty ? _debts.first.personName : '';
    return Scaffold(
      appBar: AppBar(
        title: Text(name, style: const TextStyle(fontWeight: FontWeight.w800)),
        actions: [
          if (_debts.isNotEmpty)
            PopupMenuButton<String>(
              onSelected: (value) {
                if (value == 'edit') {
                  unawaited(_editPerson());
                } else if (value == 'delete') {
                  unawaited(_deletePerson());
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(
                    value: 'edit', child: Text('تعديل الاسم والهاتف')),
                PopupMenuItem(
                    value: 'delete', child: Text('حذف الشخص وكل ديونه')),
              ],
            ),
        ],
      ),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            const SizedBox(height: 12),
            FilledButton(
                onPressed: _refresh, child: const Text('إعادة المحاولة')),
          ],
        ),
      );
    }

    final first = _debts.first;
    final summary = DebtSummary.from(_debts);
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          BalanceCard(
              summary: summary, title: 'إجمالي دين ${first.personName}'),
          if (first.phone.isNotEmpty) ...[
            const SizedBox(height: 8),
            Directionality(
              textDirection: TextDirection.ltr,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(first.phone,
                    style: const TextStyle(color: Colors.black54)),
              ),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 52,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: red),
                    onPressed: _addDebt,
                    icon: const Icon(Icons.add_rounded),
                    label: const Text('إضافة دين'),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: SizedBox(
                  height: 52,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: green),
                    onPressed: summary.remaining > 0 ? _payPerson : null,
                    icon: const Icon(Icons.payments_outlined),
                    label: const Text('تسديد دين'),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              const Expanded(
                child: Text('الديون على حدة',
                    style: TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w800, color: ink)),
              ),
              Text('${_debts.length} دين',
                  style: const TextStyle(color: Colors.black54)),
            ],
          ),
          const SizedBox(height: 12),
          ..._debts.map((d) => DebtItemCard(
                key: ValueKey(d.id),
                debt: d,
                onPay: () => _payDebt(d),
                onMenu: (a) => _onMenu(d, a),
              )),
        ],
      ),
    );
  }
}

// ===================== screens/home_page.dart =====================
enum DebtFilter { all, active, settled }

class DebtHomePage extends StatefulWidget {
  const DebtHomePage({super.key});

  @override
  State<DebtHomePage> createState() => _DebtHomePageState();
}

class _DebtHomePageState extends State<DebtHomePage> {
  List<Debt> _debts = [];
  bool _loading = true;
  String? _error;
  String _search = '';
  DebtFilter _filter = DebtFilter.all;

  @override
  void initState() {
    super.initState();
    BackupService.instance.dataVersion.addListener(_onRestored);
    DebtDatabase.changes.addListener(_onRestored);
    unawaited(_refresh());
  }

  void _onRestored() {
    if (mounted) unawaited(_refresh());
  }

  @override
  void dispose() {
    BackupService.instance.dataVersion.removeListener(_onRestored);
    DebtDatabase.changes.removeListener(_onRestored);
    super.dispose();
  }

  void _openAccount() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => const AccountSheet(),
    );
  }

  Future<void> _refresh() async {
    try {
      final debts = await DebtDatabase.instance.getDebts();
      if (!mounted) return;
      setState(() {
        _debts = debts;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = errorText(e);
      });
    }
  }

  List<PersonAccount> get _filtered {
    final q = toLatinDigits(_search.trim().toLowerCase());
    return PersonAccount.group(_debts).where((a) {
      if (_filter == DebtFilter.active && a.settled) return false;
      if (_filter == DebtFilter.settled && !a.settled) return false;
      if (q.isEmpty) return true;
      return a.name.toLowerCase().contains(q) ||
          toLatinDigits(a.phone).contains(q) ||
          a.debts.any((d) => d.title.toLowerCase().contains(q));
    }).toList();
  }

  Future<void> _addDebt() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => const DebtDialog(),
    );
    if (ok == true) await _refresh();
  }

  Future<void> _openPerson(PersonAccount account) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PersonPage(personId: account.personId),
      ),
    );
    if (mounted) await _refresh();
  }

  Future<void> _confirmDeletePerson(PersonAccount account) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('حذف ${account.name}؟'),
        content: Text(
            'سيتم حذف الشخص وجميع ديونه (${account.debts.length}) ودفعاتها نهائيًا، ولا يمكن التراجع.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('حذف الشخص'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    try {
      await DebtDatabase.instance.deletePerson(account.personId);
      await _refresh();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(errorText(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('مدير الديون', style: TextStyle(fontWeight: FontWeight.w800)),
            Text('إدارة الديون والأقساط بسهولة',
                style: TextStyle(fontSize: 12, color: Colors.black54)),
          ],
        ),
        actions: [
          ListenableBuilder(
            listenable: BackupService.instance,
            builder: (context, _) => IconButton(
              tooltip: 'الحساب والنسخ الاحتياطي',
              onPressed: _openAccount,
              icon: Icon(BackupService.instance.user != null
                  ? Icons.cloud_done_outlined
                  : Icons.cloud_off_outlined),
            ),
          ),
          IconButton(
            tooltip: 'تحديث',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 6),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addDebt,
        icon: const Icon(Icons.person_add_alt_1_rounded),
        label: const Text('شخص / دين جديد'),
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(24),
        children: [
          const SizedBox(height: 80),
          const Icon(Icons.error_outline, size: 48, color: red),
          const SizedBox(height: 12),
          Text(_error!, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          Center(
            child: FilledButton(
                onPressed: _refresh, child: const Text('إعادة المحاولة')),
          ),
        ],
      );
    }

    final list = _filtered;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
      children: [
        BalanceCard(summary: DebtSummary.from(_debts)),
        const SizedBox(height: 18),
        Row(
          children: [
            const Expanded(
              child: Text('الأشخاص',
                  style: TextStyle(
                      fontSize: 19, fontWeight: FontWeight.w800, color: ink)),
            ),
            Text('${list.length} شخص',
                style: const TextStyle(color: Colors.black54)),
          ],
        ),
        const SizedBox(height: 12),
        TextField(
          onChanged: (v) => setState(() => _search = v),
          decoration: const InputDecoration(
            hintText: 'ابحث بالاسم أو رقم الهاتف أو الدين',
            prefixIcon: Icon(Icons.search_rounded),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          children: [
            _chip('الكل', DebtFilter.all),
            _chip('عليهم دين', DebtFilter.active),
            _chip('مسدّدون', DebtFilter.settled),
          ],
        ),
        const SizedBox(height: 12),
        if (list.isEmpty)
          _emptyState()
        else
          ...list.map((a) => PersonCard(
                key: ValueKey(a.personId),
                account: a,
                onTap: () => _openPerson(a),
                onDelete: () => _confirmDeletePerson(a),
              )),
      ],
    );
  }

  Widget _chip(String label, DebtFilter value) => ChoiceChip(
        label: Text(label),
        selected: _filter == value,
        onSelected: (_) => setState(() => _filter = value),
      );

  Widget _emptyState() {
    final hasDebts = _debts.isNotEmpty;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: cardBorder),
      ),
      child: Column(
        children: [
          const Icon(Icons.receipt_long_outlined,
              size: 48, color: Colors.black26),
          const SizedBox(height: 12),
          Text(hasDebts ? 'لا توجد نتائج مطابقة' : 'لا يوجد أشخاص بعد',
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          const SizedBox(height: 5),
          Text(
              hasDebts
                  ? 'جرّب تغيير البحث أو الفلتر.'
                  : 'اضغط على «شخص / دين جديد» لتسجيل أول دين.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.black54)),
        ],
      ),
    );
  }
}

// ===================== main.dart =====================
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await BackupService.instance.init();
  runApp(const DebtManagerApp());
}

class DebtManagerApp extends StatelessWidget {
  const DebtManagerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'مدير الديون',
      theme: buildAppTheme(),
      // اللغة العربية تجعل كل الشاشات والحوارات RTL تلقائيًا
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: const DebtHomePage(),
    );
  }
}
 
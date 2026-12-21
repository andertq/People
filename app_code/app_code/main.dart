import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

final FlutterLocalNotificationsPlugin notificationsPlugin =
    FlutterLocalNotificationsPlugin();

tz.Location localLocation = tz.UTC;

Future<void> initNotifications() async {
  tzdata.initializeTimeZones();
  try {
    final String timezoneName =
        (await FlutterTimezone.getLocalTimezone()).identifier;
    localLocation = tz.getLocation(timezoneName);
  } catch (_) {
    localLocation = tz.UTC;
  }

  const AndroidInitializationSettings androidSettings =
      AndroidInitializationSettings('@mipmap/ic_launcher');
  const InitializationSettings settings =
      InitializationSettings(android: androidSettings);
  await notificationsPlugin.initialize(settings);

  await notificationsPlugin
      .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>()
      ?.requestNotificationsPermission();
}

Future<void> scheduleNotification({
  required int id,
  required String title,
  required String body,
  required DateTime when,
}) async {
  final tz.TZDateTime scheduled = tz.TZDateTime.from(when, localLocation);
  if (!scheduled.isAfter(tz.TZDateTime.now(localLocation))) return;

  const NotificationDetails details = NotificationDetails(
    android: AndroidNotificationDetails(
      'people_memories',
      'Напоминания',
      channelDescription: 'Напоминания о людях и воспоминаниях',
      importance: Importance.max,
      priority: Priority.high,
      icon: '@mipmap/ic_launcher',
    ),
  );

  await notificationsPlugin.zonedSchedule(
    id,
    title,
    body,
    scheduled,
    details,
    androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    uiLocalNotificationDateInterpretation:
        UILocalNotificationDateInterpretation.absoluteTime,
  );
}

Future<void> cancelNotification(int id) async {
  await notificationsPlugin.cancel(id);
}

int newId() => DateTime.now().microsecondsSinceEpoch % 2147483647;

DateTime parseDate(dynamic value) {
  return DateTime.tryParse(value?.toString() ?? '') ?? DateTime.now();
}

String getPersonName(AppData data, int personId) {
  try {
    return data.persons.firstWhere((p) => p.id == personId).name;
  } catch (_) {
    return 'Без имени';
  }
}

String normPhone(String s) {
  final String d = s.replaceAll(RegExp(r'\D'), '');
  return d.length > 10 ? d.substring(d.length - 10) : d;
}

Future<String> savePhotoBytes(Uint8List bytes) async {
  final Directory dir = await getApplicationDocumentsDirectory();
  final Directory photosDir = Directory('${dir.path}/photos');
  if (!photosDir.existsSync()) photosDir.createSync(recursive: true);
  final String path = '${photosDir.path}/${newId()}.jpg';
  await File(path).writeAsBytes(bytes);
  return path;
}

Future<String?> pickAndSavePhoto() async {
  final XFile? file = await ImagePicker()
      .pickImage(source: ImageSource.gallery, maxWidth: 1024, imageQuality: 85);
  if (file == null) return null;
  return savePhotoBytes(await file.readAsBytes());
}

Widget personAvatar(Person p, {double radius = 20}) {
  if (p.photoPath.isNotEmpty && File(p.photoPath).existsSync()) {
    return CircleAvatar(
      radius: radius,
      backgroundImage: FileImage(File(p.photoPath)),
    );
  }
  return CircleAvatar(
    radius: radius,
    child: Text(p.name.isNotEmpty ? p.name[0].toUpperCase() : '?'),
  );
}

Future<DateTime?> pickDateTime(BuildContext context, DateTime initial) async {
  final DateTime? date = await showDatePicker(
    context: context,
    initialDate: initial,
    firstDate: DateTime.now().subtract(const Duration(days: 3650)),
    lastDate: DateTime.now().add(const Duration(days: 3650)),
  );
  if (date == null) return null;

  final TimeOfDay? time = await showTimePicker(
    context: context,
    initialTime: TimeOfDay.fromDateTime(initial),
  );
  if (time == null) return null;

  return DateTime(date.year, date.month, date.day, time.hour, time.minute);
}

Future<bool> confirmDialog(BuildContext context, String message) async {
  final bool? result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Подтверждение'),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Да'),
        ),
      ],
    ),
  );
  return result ?? false;
}

Future<void> removePerson(AppData data, int personId) async {
  try {
    final Person p = data.persons.firstWhere((p) => p.id == personId);
    if (p.photoPath.isNotEmpty && File(p.photoPath).existsSync()) {
      File(p.photoPath).deleteSync();
    }
  } catch (_) {}

  final List<int> reminderIds = data.reminders
      .where((r) => r.personId == personId)
      .map((r) => r.id)
      .toList();
  for (final int id in reminderIds) {
    await cancelNotification(id);
  }

  data.persons.removeWhere((p) => p.id == personId);
  data.memories.removeWhere((m) => m.personId == personId);
  data.reminders.removeWhere((r) => r.personId == personId);
}

Future<void> showAddPersonDialog(
  BuildContext context,
  AppData data,
  Future<void> Function() onSave,
) async {
  final TextEditingController nameController = TextEditingController();
  final TextEditingController phoneController = TextEditingController();
  final TextEditingController notesController = TextEditingController();

  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Новый человек'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              decoration: const InputDecoration(labelText: 'Имя *'),
            ),
            TextField(
              controller: phoneController,
              decoration: const InputDecoration(labelText: 'Телефон'),
              keyboardType: TextInputType.phone,
            ),
            TextField(
              controller: notesController,
              decoration: const InputDecoration(
                labelText: 'Заметки, факты, предпочтения',
              ),
              maxLines: 4,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () async {
            final String name = nameController.text.trim();
            if (name.isEmpty) return;

            data.persons.add(
              Person(
                id: newId(),
                name: name,
                phone: phoneController.text.trim(),
                notes: notesController.text.trim(),
              ),
            );
            Navigator.pop(dialogContext);
            await onSave();
          },
          child: const Text('Сохранить'),
        ),
      ],
    ),
  );
}

Future<void> showAddMemoryDialog(
  BuildContext context,
  AppData data,
  Future<void> Function() onSave, {
  int? fixedPersonId,
}) async {
  if (data.persons.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Сначала добавьте хотя бы одного человека')),
    );
    return;
  }

  final TextEditingController textController = TextEditingController();
  int? selectedPersonId = fixedPersonId ?? data.persons.first.id;

  await showDialog<void>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: const Text('Новое воспоминание'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (fixedPersonId == null)
                DropdownButtonFormField<int>(
                  value: selectedPersonId,
                  decoration: const InputDecoration(labelText: 'Человек'),
                  items: data.persons
                      .map((p) => DropdownMenuItem(
                            value: p.id,
                            child:
                                Text(p.name, overflow: TextOverflow.ellipsis),
                          ))
                      .toList(),
                  onChanged: (value) =>
                      setDialogState(() => selectedPersonId = value),
                ),
              const SizedBox(height: 12),
              TextField(
                controller: textController,
                decoration:
                    const InputDecoration(labelText: 'Что запомнить *'),
                maxLines: 5,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () async {
              final String text = textController.text.trim();
              if (text.isEmpty || selectedPersonId == null) return;

              data.memories.add(
                Memory(
                  id: newId(),
                  personId: selectedPersonId!,
                  text: text,
                  date: DateTime.now(),
                ),
              );
              Navigator.pop(dialogContext);
              await onSave();
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    ),
  );
}

Future<void> showAddReminderDialog(
  BuildContext context,
  AppData data,
  Future<void> Function() onSave, {
  int? fixedPersonId,
}) async {
  if (data.persons.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Сначала добавьте хотя бы одного человека')),
    );
    return;
  }

  final TextEditingController textController = TextEditingController();
  int? selectedPersonId = fixedPersonId ?? data.persons.first.id;
  DateTime when = DateTime.now().add(const Duration(hours: 1));
  final DateFormat formatter = DateFormat('dd.MM.yyyy HH:mm');

  await showDialog<void>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: const Text('Новое напоминание'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (fixedPersonId == null)
                DropdownButtonFormField<int>(
                  value: selectedPersonId,
                  decoration: const InputDecoration(labelText: 'Человек'),
                  items: data.persons
                      .map((p) => DropdownMenuItem(
                            value: p.id,
                            child:
                                Text(p.name, overflow: TextOverflow.ellipsis),
                          ))
                      .toList(),
                  onChanged: (value) =>
                      setDialogState(() => selectedPersonId = value),
                ),
              const SizedBox(height: 12),
              TextField(
                controller: textController,
                decoration:
                    const InputDecoration(labelText: 'О чем напомнить *'),
                maxLines: 3,
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.event),
                title: const Text('Когда'),
                subtitle: Text(formatter.format(when)),
                trailing: FilledButton.tonal(
                  onPressed: () async {
                    final DateTime? picked =
                        await pickDateTime(dialogContext, when);
                    if (picked != null) {
                      setDialogState(() => when = picked);
                    }
                  },
                  child: const Text('Выбрать'),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () async {
              final String text = textController.text.trim();
              if (text.isEmpty || selectedPersonId == null) return;

              final Reminder reminder = Reminder(
                id: newId(),
                personId: selectedPersonId!,
                text: text,
                when: when,
              );
              data.reminders.add(reminder);
              final String personName =
                  getPersonName(data, reminder.personId);

              Navigator.pop(dialogContext);
              await onSave();
              await scheduleNotification(
                id: reminder.id,
                title: 'Напоминание: $personName',
                body: reminder.text,
                when: reminder.when,
              );
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    ),
  );
}

Future<void> importFromContacts(
  BuildContext context,
  AppData data,
  Future<void> Function() onSave,
) async {
  final bool granted = await FlutterContacts.requestPermission();
  if (!granted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Нет доступа к контактам')),
    );
    return;
  }

  final List<Contact> all = await FlutterContacts.getContacts(
    withProperties: true,
    withPhoto: true,
  );
  final List<Contact> list = all
      .where((c) => c.phones.isNotEmpty && c.displayName.isNotEmpty)
      .toList();

  if (list.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('В контактах нет людей с телефонами')),
    );
    return;
  }

  final Set<int> selected = <int>{};

  final bool? doImport = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: Text('Контакты (${list.length})'),
        content: SizedBox(
          width: double.maxFinite,
          height: MediaQuery.of(context).size.height * 0.6,
          child: ListView.builder(
            itemCount: list.length,
            itemBuilder: (context, i) {
              final Contact c = list[i];
              return CheckboxListTile(
                value: selected.contains(i),
                onChanged: (v) {
                  setDialogState(() {
                    if (v == true) {
                      selected.add(i);
                    } else {
                      selected.remove(i);
                    }
                  });
                },
                title:
                    Text(c.displayName, overflow: TextOverflow.ellipsis),
                subtitle: Text(c.phones.first.number),
                secondary: (c.photo != null && c.photo!.isNotEmpty)
                    ? CircleAvatar(backgroundImage: MemoryImage(c.photo!))
                    : CircleAvatar(
                        child: Text(c.displayName[0].toUpperCase()),
                      ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => setDialogState(() {
              selected.addAll(List.generate(list.length, (i) => i));
            }),
            child: const Text('Все'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text('Импорт (${selected.length})'),
          ),
        ],
      ),
    ),
  );

  if (doImport != true || selected.isEmpty) return;

  int added = 0;
  for (final int i in selected) {
    final Contact c = list[i];
    final String phone = c.phones.first.number;
    final String norm = normPhone(phone);
    final bool exists = data.persons
        .any((p) => norm.isNotEmpty && normPhone(p.phone) == norm);
    if (exists) continue;

    String photoPath = '';
    if (c.photo != null && c.photo!.isNotEmpty) {
      try {
        photoPath = await savePhotoBytes(c.photo!);
      } catch (_) {}
    }

    data.persons.add(
      Person(
        id: newId(),
        name: c.displayName,
        phone: phone,
        notes: '',
        photoPath: photoPath,
      ),
    );
    added++;
  }

  await onSave();
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text('Добавлено людей: $added')),
  );
}

Future<void> exportBackup(BuildContext context, AppData data) async {
  final List<Map<String, dynamic>> personsJson = data.persons.map((p) {
    final Map<String, dynamic> m = p.toJson();
    if (p.photoPath.isNotEmpty && File(p.photoPath).existsSync()) {
      try {
        m['photoBase64'] = base64Encode(File(p.photoPath).readAsBytesSync());
      } catch (_) {}
    }
    return m;
  }).toList();

  final Map<String, dynamic> payload = {
    'persons': personsJson,
    'memories': data.memories.map((e) => e.toJson()).toList(),
    'reminders': data.reminders.map((e) => e.toJson()).toList(),
  };

  final Directory dir = await getTemporaryDirectory();
  final File file = File('${dir.path}/people_backup.json');
  await file.writeAsString(jsonEncode(payload));

  await Share.shareXFiles(
    [XFile(file.path)],
    text: 'Резервная копия «Люди и воспоминания»',
  );
}

Future<void> importBackup(
  BuildContext context,
  AppData data,
  Future<void> Function() onSave,
) async {
  final FilePickerResult? result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: ['json'],
  );
  final String? path = result?.files.single.path;
  if (path == null) return;

  final bool ok = await confirmDialog(
    context,
    'Заменить все текущие данные данными из резервной копии?',
  );
  if (!ok) return;

  try {
    final Map<String, dynamic> map =
        jsonDecode(await File(path).readAsString()) as Map<String, dynamic>;

    final List<Person> newPersons = [];
    for (final dynamic e in (map['persons'] as List<dynamic>)) {
      final Map<String, dynamic> m = e as Map<String, dynamic>;
      final Person p = Person.fromJson(m);
      final String? b64 = m['photoBase64'] as String?;
      if (b64 != null && b64.isNotEmpty) {
        try {
          p.photoPath = await savePhotoBytes(base64Decode(b64));
        } catch (_) {}
      }
      newPersons.add(p);
    }

    data.persons = newPersons;
    data.memories = (map['memories'] as List<dynamic>? ?? [])
        .map((e) => Memory.fromJson(e as Map<String, dynamic>))
        .toList();
    data.reminders = (map['reminders'] as List<dynamic>? ?? [])
        .map((e) => Reminder.fromJson(e as Map<String, dynamic>))
        .toList();

    await onSave();

    for (final Reminder r in data.reminders) {
      if (r.when.isAfter(DateTime.now())) {
        await scheduleNotification(
          id: r.id,
          title: 'Напоминание: ${getPersonName(data, r.personId)}',
          body: r.text,
          when: r.when,
        );
      }
    }

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Копия восстановлена')),
    );
  } catch (_) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Не удалось прочитать файл копии')),
    );
  }
}

class Person {
  Person({
    required this.id,
    required this.name,
    this.phone = '',
    this.notes = '',
    this.photoPath = '',
  });

  final int id;
  String name;
  String phone;
  String notes;
  String photoPath;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'phone': phone,
        'notes': notes,
        'photoPath': photoPath,
      };

  factory Person.fromJson(Map<String, dynamic> json) => Person(
        id: (json['id'] as num?)?.toInt() ?? newId(),
        name: json['name']?.toString() ?? '',
        phone: json['phone']?.toString() ?? '',
        notes: json['notes']?.toString() ?? '',
        photoPath: json['photoPath']?.toString() ?? '',
      );
}

class Memory {
  Memory({
    required this.id,
    required this.personId,
    required this.text,
    required this.date,
  });

  final int id;
  int personId;
  String text;
  DateTime date;

  Map<String, dynamic> toJson() => {
        'id': id,
        'personId': personId,
        'text': text,
        'date': date.toIso8601String(),
      };

  factory Memory.fromJson(Map<String, dynamic> json) => Memory(
        id: (json['id'] as num?)?.toInt() ?? newId(),
        personId: (json['personId'] as num?)?.toInt() ?? 0,
        text: json['text']?.toString() ?? '',
        date: parseDate(json['date']),
      );
}

class Reminder {
  Reminder({
    required this.id,
    required this.personId,
    required this.text,
    required this.when,
  });

  final int id;
  int personId;
  String text;
  DateTime when;

  Map<String, dynamic> toJson() => {
        'id': id,
        'personId': personId,
        'text': text,
        'when': when.toIso8601String(),
      };

  factory Reminder.fromJson(Map<String, dynamic> json) => Reminder(
        id: (json['id'] as num?)?.toInt() ?? newId(),
        personId: (json['personId'] as num?)?.toInt() ?? 0,
        text: json['text']?.toString() ?? '',
        when: parseDate(json['when']),
      );
}

class AppData {
  List<Person> persons = [];
  List<Memory> memories = [];
  List<Reminder> reminders = [];

  Future<void> load() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();

    persons = (jsonDecode(prefs.getString('persons') ?? '[]') as List<dynamic>)
        .map((e) => Person.fromJson(e as Map<String, dynamic>))
        .toList();
    memories =
        (jsonDecode(prefs.getString('memories') ?? '[]') as List<dynamic>)
            .map((e) => Memory.fromJson(e as Map<String, dynamic>))
            .toList();
    reminders =
        (jsonDecode(prefs.getString('reminders') ?? '[]') as List<dynamic>)
            .map((e) => Reminder.fromJson(e as Map<String, dynamic>))
            .toList();
  }

  Future<void> save() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        'persons', jsonEncode(persons.map((e) => e.toJson()).toList()));
    await prefs.setString(
        'memories', jsonEncode(memories.map((e) => e.toJson()).toList()));
    await prefs.setString(
        'reminders', jsonEncode(reminders.map((e) => e.toJson()).toList()));
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initNotifications();
  runApp(const PeopleMemoryApp());
}

class PeopleMemoryApp extends StatelessWidget {
  const PeopleMemoryApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Люди и воспоминания',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final AppData data = AppData();
  bool loading = true;
  int tabIndex = 0;
  String search = '';
  final DateFormat dateTimeFormatter = DateFormat('dd.MM.yyyy HH:mm');

  @override
  void initState() {
    super.initState();
    loadData();
  }

  Future<void> loadData() async {
    await data.load();
    if (mounted) setState(() => loading = false);
  }

  Future<void> saveData() async {
    await data.save();
    if (mounted) setState(() {});
  }

  String personName(int personId) => getPersonName(data, personId);

  List<Person> get filteredPersons {
    final String q = search.trim().toLowerCase();
    final List<Person> result = q.isEmpty
        ? List<Person>.from(data.persons)
        : data.persons.where((p) {
            return p.name.toLowerCase().contains(q) ||
                p.phone.toLowerCase().contains(q) ||
                p.notes.toLowerCase().contains(q);
          }).toList();
    result.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return result;
  }

  List<Memory> get filteredMemories {
    final String q = search.trim().toLowerCase();
    final List<Memory> result = q.isEmpty
        ? List<Memory>.from(data.memories)
        : data.memories.where((m) {
            return m.text.toLowerCase().contains(q) ||
                getPersonName(data, m.personId).toLowerCase().contains(q);
          }).toList();
    result.sort((a, b) => b.date.compareTo(a.date));
    return result;
  }

  List<Reminder> get filteredReminders {
    final String q = search.trim().toLowerCase();
    final List<Reminder> result = q.isEmpty
        ? List<Reminder>.from(data.reminders)
        : data.reminders.where((r) {
            return r.text.toLowerCase().contains(q) ||
                getPersonName(data, r.personId).toLowerCase().contains(q);
          }).toList();
    result.sort((a, b) => a.when.compareTo(b.when));
    return result;
  }

  String get addButtonLabel {
    if (tabIndex == 0) return 'Человек';
    if (tabIndex == 1) return 'Воспоминание';
    return 'Напоминание';
  }

  void onAddPressed() {
    if (tabIndex == 0) {
      showAddPersonDialog(context, data, saveData);
    } else if (tabIndex == 1) {
      showAddMemoryDialog(context, data, saveData);
    } else {
      showAddReminderDialog(context, data, saveData);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Люди и воспоминания'),
        actions: [
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'contacts') importFromContacts(context, data, saveData);
              if (v == 'export') exportBackup(context, data);
              if (v == 'import') importBackup(context, data, saveData);
            },
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: 'contacts',
                child: Text('Импорт из контактов'),
              ),
              PopupMenuItem(
                value: 'export',
                child: Text('Сохранить копию (экспорт)'),
              ),
              PopupMenuItem(
                value: 'import',
                child: Text('Восстановить из копии'),
              ),
            ],
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(68),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: TextField(
              onChanged: (value) => setState(() => search = value),
              decoration: InputDecoration(
                hintText: 'Поиск...',
                prefixIcon: const Icon(Icons.search),
                filled: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
        ),
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : buildTabContent(),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tabIndex,
        onDestinationSelected: (index) => setState(() => tabIndex = index),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.people_outline),
            selectedIcon: Icon(Icons.people),
            label: 'Люди',
          ),
          NavigationDestination(
            icon: Icon(Icons.auto_stories_outlined),
            selectedIcon: Icon(Icons.auto_stories),
            label: 'Воспоминания',
          ),
          NavigationDestination(
            icon: Icon(Icons.notifications_none),
            selectedIcon: Icon(Icons.notifications),
            label: 'Напоминания',
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: onAddPressed,
        icon: const Icon(Icons.add),
        label: Text(addButtonLabel),
      ),
    );
  }

  Widget buildTabContent() {
    if (tabIndex == 0) return buildPeople();
    if (tabIndex == 1) return buildMemories();
    return buildReminders();
  }

  Widget emptyState(String title, String subtitle) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.inbox_outlined,
                size: 44, color: Theme.of(context).colorScheme.outline),
            const SizedBox(height: 12),
            Text(title,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(subtitle,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium),
          ],
        ),
      ),
    );
  }

  Widget buildPeople() {
    final List<Person> persons = filteredPersons;
    if (persons.isEmpty) {
      return emptyState(
        'Пока нет людей',
        'Добавьте контакт вручную или через меню ⋮ → Импорт из контактов',
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
      itemCount: persons.length,
      itemBuilder: (context, index) {
        final Person person = persons[index];
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 5),
          child: ListTile(
            leading: personAvatar(person),
            title: Text(person.name,
                style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (person.phone.isNotEmpty) Text(person.phone),
                if (person.notes.isNotEmpty)
                  Text(person.notes,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                final bool ok = await confirmDialog(
                  context,
                  'Удалить ${person.name} и все связанные воспоминания/напоминания?',
                );
                if (!ok) return;
                await removePerson(data, person.id);
                await saveData();
              },
            ),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => PersonPage(
                    person: person,
                    data: data,
                    onSave: saveData,
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget buildMemories() {
    final List<Memory> memories = filteredMemories;
    if (memories.isEmpty) {
      return emptyState(
        'Пока нет воспоминаний',
        'Добавьте важную информацию, детали разговоров и факты о людях',
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
      itemCount: memories.length,
      itemBuilder: (context, index) {
        final Memory memory = memories[index];
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 5),
          child: ListTile(
            title: Text(memory.text),
            subtitle: Text(
              '${personName(memory.personId)} • ${dateTimeFormatter.format(memory.date)}',
            ),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                data.memories.removeWhere((m) => m.id == memory.id);
                await saveData();
              },
            ),
          ),
        );
      },
    );
  }

  Widget buildReminders() {
    final List<Reminder> reminders = filteredReminders;
    if (reminders.isEmpty) {
      return emptyState(
        'Пока нет напоминаний',
        'Добавьте напоминание: позвонить, написать, встретиться, уточнить',
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
      itemCount: reminders.length,
      itemBuilder: (context, index) {
        final Reminder reminder = reminders[index];
        final bool past = reminder.when.isBefore(DateTime.now());
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 5),
          child: ListTile(
            title: Text(reminder.text),
            subtitle: Text(
              '${personName(reminder.personId)} • ${dateTimeFormatter.format(reminder.when)}',
              style: TextStyle(color: past ? Colors.redAccent : null),
            ),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                await cancelNotification(reminder.id);
                data.reminders.removeWhere((r) => r.id == reminder.id);
                await saveData();
              },
            ),
          ),
        );
      },
    );
  }
}

class PersonPage extends StatefulWidget {
  const PersonPage({
    super.key,
    required this.person,
    required this.data,
    required this.onSave,
  });

  final Person person;
  final AppData data;
  final Future<void> Function() onSave;

  @override
  State<PersonPage> createState() => _PersonPageState();
}

class _PersonPageState extends State<PersonPage> {
  final DateFormat dateTimeFormatter = DateFormat('dd.MM.yyyy HH:mm');

  List<Memory> get memories {
    final List<Memory> result = widget.data.memories
        .where((m) => m.personId == widget.person.id)
        .toList();
    result.sort((a, b) => b.date.compareTo(a.date));
    return result;
  }

  List<Reminder> get reminders {
    final List<Reminder> result = widget.data.reminders
        .where((r) => r.personId == widget.person.id)
        .toList();
    result.sort((a, b) => a.when.compareTo(b.when));
    return result;
  }

  Future<void> refresh() async {
    await widget.onSave();
    if (mounted) setState(() {});
  }

  Future<void> changePhoto() async {
    final String? path = await pickAndSavePhoto();
    if (path == null) return;
    widget.person.photoPath = path;
    await refresh();
  }

  Future<void> removePhoto() async {
    try {
      if (widget.person.photoPath.isNotEmpty &&
          File(widget.person.photoPath).existsSync()) {
        File(widget.person.photoPath).deleteSync();
      }
    } catch (_) {}
    widget.person.photoPath = '';
    await refresh();
  }

  Future<void> deleteThisPerson() async {
    final bool ok = await confirmDialog(
      context,
      'Удалить ${widget.person.name} и все связанные воспоминания/напоминания?',
    );
    if (!ok) return;
    await removePerson(widget.data, widget.person.id);
    await widget.onSave();
    if (mounted) Navigator.pop(context);
  }

  Widget sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(text, style: Theme.of(context).textTheme.titleMedium),
    );
  }

  Widget emptyText(String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(text,
          style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant)),
    );
  }

  Widget memoryItem(Memory memory) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        title: Text(memory.text),
        subtitle: Text(dateTimeFormatter.format(memory.date)),
        trailing: IconButton(
          icon: const Icon(Icons.delete_outline),
          onPressed: () async {
            widget.data.memories.removeWhere((m) => m.id == memory.id);
            await refresh();
          },
        ),
      ),
    );
  }

  Widget reminderItem(Reminder reminder) {
    final bool past = reminder.when.isBefore(DateTime.now());
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        title: Text(reminder.text),
        subtitle: Text(
          dateTimeFormatter.format(reminder.when),
          style: TextStyle(color: past ? Colors.redAccent : null),
        ),
        trailing: IconButton(
          icon: const Icon(Icons.delete_outline),
          onPressed: () async {
            await cancelNotification(reminder.id);
            widget.data.reminders.removeWhere((r) => r.id == reminder.id);
            await refresh();
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.person.name),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_outline),
            onPressed: deleteThisPerson,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      personAvatar(widget.person, radius: 32),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(widget.person.name,
                                style:
                                    Theme.of(context).textTheme.titleMedium),
                            if (widget.person.phone.isNotEmpty)
                              Text(widget.person.phone),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Поставить фото',
                        icon: const Icon(Icons.photo_camera),
                        onPressed: changePhoto,
                      ),
                    ],
                  ),
                  if (widget.person.photoPath.isNotEmpty)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: removePhoto,
                        child: const Text('Убрать фото'),
                      ),
                    ),
                  if (widget.person.notes.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.notes, size: 18),
                          const SizedBox(width: 8),
                          Expanded(child: Text(widget.person.notes)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: () => showAddMemoryDialog(
                  context,
                  widget.data,
                  refresh,
                  fixedPersonId: widget.person.id,
                ),
                icon: const Icon(Icons.add),
                label: const Text('Воспоминание'),
              ),
              OutlinedButton.icon(
                onPressed: () => showAddReminderDialog(
                  context,
                  widget.data,
                  refresh,
                  fixedPersonId: widget.person.id,
                ),
                icon: const Icon(Icons.alarm_add),
                label: const Text('Напоминание'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          sectionTitle('Воспоминания'),
          if (memories.isEmpty)
            emptyText('Пока нет воспоминаний')
          else
            ...memories.map(memoryItem),
          const SizedBox(height: 16),
          sectionTitle('Напоминания'),
          if (reminders.isEmpty)
            emptyText('Пока нет напоминаний')
          else
            ...reminders.map(reminderItem),
        ],
      ),
    );
  }
}

import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  tzdata.initializeTimeZones();
  try {
    final zone = await FlutterTimezone.getLocalTimezone();
    tz.setLocalLocation(tz.getLocation(zone.identifier));
  } catch (_) {}
  await ReminderService.init();
  runApp(const DhikriApp());
}

class ReminderService {
  static final plugin = FlutterLocalNotificationsPlugin();
  static Future<void> init() async {
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    await plugin.initialize(const InitializationSettings(android: android));
  }

  static Future<void> schedule(Map<String, String> times) async {
    final android = plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await android?.requestNotificationsPermission();
    await plugin.cancelAll();
    const details = NotificationDetails(
      android: AndroidNotificationDetails('prayer_times', 'تذكير الصلاة',
        channelDescription: 'تنبيهات دخول وقت الصلاة', importance: Importance.max,
        priority: Priority.high, playSound: true),
    );
    const prayers = ['الفجر', 'الظهر', 'العصر', 'المغرب', 'العشاء'];
    const keys = ['Fajr', 'Dhuhr', 'Asr', 'Maghrib', 'Isha'];
    for (var i = 0; i < keys.length; i++) {
      final raw = times[keys[i]];
      if (raw == null) continue;
      final match = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(raw);
      if (match == null) continue;
      final now = tz.TZDateTime.now(tz.local);
      var when = tz.TZDateTime(tz.local, now.year, now.month, now.day,
        int.parse(match.group(1)!), int.parse(match.group(2)!));
      if (!when.isAfter(now)) when = when.add(const Duration(days: 1));
      await plugin.zonedSchedule(i + 1, 'حان وقت صلاة ${prayers[i]}',
        'حيّ على الصلاة، واجعل صلاتك نور يومك.', when, details,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        matchDateTimeComponents: DateTimeComponents.time,
      );
    }
  }
}

class DhikriApp extends StatelessWidget {
  const DhikriApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false, title: 'ذِكري',
    theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff087f68), brightness: Brightness.light),
      scaffoldBackgroundColor: const Color(0xfff5f7f4), useMaterial3: true,
      fontFamily: 'sans-serif'),
    home: const HomePage(),
  );
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final cityController = TextEditingController(text: 'Rabat');
  final countryController = TextEditingController(text: 'Morocco');
  Map<String, String> times = {};
  String date = '', status = '', nextPrayer = '';
  bool loading = false, reminders = false;
  int tab = 0;
  int counter = 0;
  static const prayerNames = {'Fajr':'الفجر','Sunrise':'الشروق','Dhuhr':'الظهر','Asr':'العصر','Maghrib':'المغرب','Isha':'العشاء'};

  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    cityController.text = p.getString('city') ?? 'Rabat';
    countryController.text = p.getString('country') ?? 'Morocco';
    counter = p.getInt('counter') ?? 0;
    reminders = p.getBool('reminders') ?? false;
    await fetchTimes();
  }
  Future<void> fetchTimes() async {
    setState(() { loading = true; status = ''; });
    try {
      final city = cityController.text.trim();
      final country = countryController.text.trim();
      if (city.isEmpty || country.isEmpty) throw Exception('دخل المدينة والدولة');
      final uri = Uri.https('api.aladhan.com', '/v1/timingsByCity', {'city':city,'country':country,'method':'21'});
      final response = await http.get(uri).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) throw Exception('تعذر جلب أوقات الصلاة');
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      if (body['code'] != 200) throw Exception('المدينة أو الدولة غير معروفة');
      final data = body['data'] as Map<String, dynamic>;
      final t = data['timings'] as Map<String, dynamic>;
      final fresh = <String,String>{};
      for (final k in prayerNames.keys) { fresh[k] = (t[k] ?? '').toString().split(' ').first; }
      final p = await SharedPreferences.getInstance();
      await p.setString('city', city); await p.setString('country', country);
      if (reminders) await ReminderService.schedule(fresh);
      if (!mounted) return;
      setState(() { times = fresh; date = data['date']['readable']?.toString() ?? ''; });
      _findNext();
    } catch (e) {
      if (mounted) setState(() { status = e.toString().replaceFirst('Exception: ', ''); });
    } finally { if (mounted) setState(() { loading = false; }); }
  }
  void _findNext() {
    const keys = ['Fajr','Dhuhr','Asr','Maghrib','Isha'];
    final now = TimeOfDay.now();
    final current = now.hour * 60 + now.minute;
    for (final k in keys) {
      final v = times[k] ?? '';
      final m = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(v);
      if (m != null && int.parse(m.group(1)!) * 60 + int.parse(m.group(2)!) > current) {
        nextPrayer = prayerNames[k]!; return;
      }
    }
    nextPrayer = 'الفجر';
  }
  Future<void> toggleReminders(bool value) async {
    setState(() => reminders = value);
    final p = await SharedPreferences.getInstance(); await p.setBool('reminders', value);
    if (value && times.isNotEmpty) { await ReminderService.schedule(times); }
    else { await ReminderService.plugin.cancelAll(); }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value ? 'تم تفعيل تنبيهات الصلاة' : 'تم إيقاف التنبيهات')));
  }
  Future<void> increment() async {
    setState(() => counter++);
    final p = await SharedPreferences.getInstance(); await p.setInt('counter', counter);
  }
  @override
  void dispose() { cityController.dispose(); countryController.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) => Directionality(textDirection: TextDirection.rtl, child: Scaffold(
    appBar: AppBar(title: const Row(children:[Icon(Icons.nightlight_round), SizedBox(width:8), Text('ذِكري', style: TextStyle(fontWeight: FontWeight.bold))]),
      actions:[IconButton(onPressed: fetchTimes, icon: const Icon(Icons.refresh), tooltip:'تحديث الأوقات')]),
    body: IndexedStack(index:tab, children:[_prayerPage(), _adhkarPage(), _settingsPage()]),
    bottomNavigationBar: NavigationBar(selectedIndex:tab, onDestinationSelected:(v)=>setState(()=>tab=v), destinations: const [
      NavigationDestination(icon:Icon(Icons.mosque_outlined),selectedIcon:Icon(Icons.mosque),label:'الصلاة'),
      NavigationDestination(icon:Icon(Icons.auto_awesome_outlined),selectedIcon:Icon(Icons.auto_awesome),label:'الأذكار'),
      NavigationDestination(icon:Icon(Icons.settings_outlined),selectedIcon:Icon(Icons.settings),label:'الإعدادات'),
    ]),
  ));

  Widget _prayerPage() => RefreshIndicator(onRefresh:fetchTimes, child: ListView(padding:const EdgeInsets.all(16), children:[
    Container(padding:const EdgeInsets.all(20), decoration:BoxDecoration(gradient:const LinearGradient(colors:[Color(0xff075e50),Color(0xff129477)]),borderRadius:BorderRadius.circular(24)), child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      const Text('السلام عليك 🌙',style:TextStyle(color:Colors.white70,fontSize:16)), const SizedBox(height:8),
      Text('${cityController.text}، ${countryController.text}',style:const TextStyle(color:Colors.white,fontSize:20,fontWeight:FontWeight.bold)),
      const SizedBox(height:12), Text(date.isEmpty?'مواقيت الصلاة اليومية':date,style:const TextStyle(color:Colors.white70)),
      const SizedBox(height:18), const Text('الصلاة القادمة',style:TextStyle(color:Colors.white70)),
      Text(nextPrayer.isEmpty?'—':nextPrayer,style:const TextStyle(color:Colors.white,fontSize:30,fontWeight:FontWeight.bold)),
    ])),
    const SizedBox(height:18), Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[const Text('مواقيت الصلاة',style:TextStyle(fontSize:19,fontWeight:FontWeight.bold)),TextButton.icon(onPressed:fetchTimes,icon:const Icon(Icons.refresh),label:const Text('تحديث'))]),
    if (loading) const Padding(padding:EdgeInsets.all(25),child:Center(child:CircularProgressIndicator())),
    if (status.isNotEmpty) Container(padding:const EdgeInsets.all(12),decoration:BoxDecoration(color:Colors.orange.shade50,borderRadius:BorderRadius.circular(12)),child:Text('$status\nتأكد من الإنترنت واسم المدينة والدولة.',style:TextStyle(color:Colors.orange.shade900))),
    ...prayerNames.entries.map((e)=>Card(margin:const EdgeInsets.only(bottom:8),child:ListTile(leading:CircleAvatar(backgroundColor:const Color(0xffe0f1eb),child:Icon(e.key=='Sunrise'?Icons.wb_sunny_outlined:Icons.mosque,color:const Color(0xff087f68))),title:Text(e.value,style:const TextStyle(fontWeight:FontWeight.w600)),trailing:Text(times[e.key]??'--:--',style:const TextStyle(fontSize:17,fontWeight:FontWeight.bold))))),
    const SizedBox(height:10), SwitchListTile(title:const Text('تنبيهات أوقات الصلاة',style:TextStyle(fontWeight:FontWeight.bold)),subtitle:const Text('إشعار عند دخول وقت كل صلاة'),value:reminders,onChanged:times.isEmpty?null:toggleReminders,secondary:const Icon(Icons.notifications_active_outlined)),
    const SizedBox(height:12), const Text('﴿ أَقِمِ الصَّلَاةَ لِذِكْرِي ﴾',textAlign:TextAlign.center,style:TextStyle(fontSize:18,color:Color(0xff087f68),fontWeight:FontWeight.bold)),
  ]));

  Widget _adhkarPage() => ListView(padding:const EdgeInsets.all(16),children:[
    const Text('الأذكار والتسبيح',style:TextStyle(fontSize:22,fontWeight:FontWeight.bold)), const SizedBox(height:6), const Text('اجعل لسانك رطباً بذكر الله'),
    const SizedBox(height:16), _zikrCard('سُبْحَانَ اللَّهِ وَبِحَمْدِهِ','100 مرة'),
    _zikrCard('أَسْتَغْفِرُ اللَّهَ وَأَتُوبُ إِلَيْهِ','100 مرة'),
    _zikrCard('لَا إِلَهَ إِلَّا اللَّهُ وَحْدَهُ لَا شَرِيكَ لَهُ','ذكر عظيم'),
    _zikrCard('سُبْحَانَ اللَّهِ، وَالْحَمْدُ لِلَّهِ، وَلَا إِلَهَ إِلَّا اللَّهُ، وَاللَّهُ أَكْبَرُ','تسبيح'),
    Card(child:Padding(padding:const EdgeInsets.all(18),child:Column(children:[const Text('عداد التسبيح',style:TextStyle(fontSize:18,fontWeight:FontWeight.bold)),const SizedBox(height:12),Text('$counter',style:const TextStyle(fontSize:42,fontWeight:FontWeight.bold,color:Color(0xff087f68))),const SizedBox(height:10),FilledButton.icon(onPressed:increment,icon:const Icon(Icons.add),label:const Text('سبّح')),TextButton(onPressed:()async{setState(()=>counter=0);final p=await SharedPreferences.getInstance();await p.setInt('counter',0);},child:const Text('تصفير العداد'))]))),
  ]);
  Widget _zikrCard(String text,String sub)=>Card(margin:const EdgeInsets.only(bottom:10),child:Padding(padding:const EdgeInsets.all(18),child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[Text(text,textAlign:TextAlign.center,style:const TextStyle(fontSize:20,height:1.8,fontWeight:FontWeight.w600)),const SizedBox(height:8),Text(sub,textAlign:TextAlign.center,style:TextStyle(color:Colors.grey.shade600))])));

  Widget _settingsPage()=>ListView(padding:const EdgeInsets.all(16),children:[
    const Text('إعدادات الموقع',style:TextStyle(fontSize:22,fontWeight:FontWeight.bold)),const SizedBox(height:8),const Text('أدخل مدينتك ودولتك لحساب مواقيت الصلاة حسب طريقة وزارة الأوقاف المغربية (عند اختيار المغرب).'),const SizedBox(height:18),
    TextField(controller:cityController,decoration:const InputDecoration(labelText:'المدينة',hintText:'مثال: Rabat',prefixIcon:Icon(Icons.location_city),border:OutlineInputBorder())),const SizedBox(height:12),
    TextField(controller:countryController,decoration:const InputDecoration(labelText:'الدولة',hintText:'مثال: Morocco',prefixIcon:Icon(Icons.public),border:OutlineInputBorder())),const SizedBox(height:16),
    FilledButton.icon(onPressed:loading?null:fetchTimes,icon:const Icon(Icons.save),label:const Text('حفظ وجلب أوقات الصلاة')),
    const SizedBox(height:20),const Card(child:Padding(padding:EdgeInsets.all(16),child:Text('ملاحظة: يلزم اتصال بالإنترنت لجلب المواقيت. التنبيهات تُجدول على هذا الجهاز، وقد تتأثر بإعدادات توفير البطارية.'))),
    const SizedBox(height:12),const Text('ذِكري • رفيقك للصلاة والذكر',textAlign:TextAlign.center,style:TextStyle(color:Colors.grey)),
  ]);
}

import 'package:flutter/services.dart';

Future<List<String>?> androidLedger(String path, List<String>? write) =>
    const MethodChannel('workcalendar/storage')
        .invokeListMethod<String>('ledger', {'path': path, 'write': write});

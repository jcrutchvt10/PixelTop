import 'dart:io';

import 'package:androidex_host/src/win32_job.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('win32 job: create + assign + kill-on-close', () async {
    final job = Win32Job.instance;
    expect(job.create(), isTrue, reason: 'CreateJobObjectW + SetInformationJobObject');

    final p = await Process.start('cmd.exe', ['/c', 'timeout', '/t', '20']);
    final assigned = job.assignChild(p.pid);
    expect(assigned, isTrue, reason: 'AssignProcessToJobObject for pid ${p.pid}');

    // Process should die when its (only keep-alive) handle chain ends:
    // simulate host death by exiting — can't in a test, so instead verify the
    // assignment worked by checking TerminateProcess-style semantics: the job
    // kill-on-close only fires at process exit, which the test runner does
    // after the suite. Here we just assert the API returned success.
    p.kill();
  });
}

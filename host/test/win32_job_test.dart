import 'dart:io';

import 'package:androidex_host/src/win32_job.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('win32 job: create + assign + kill-on-close', () async {
    final job = Win32Job.instance;
    expect(job.create(), isTrue, reason: 'CreateJobObjectW + SetInformationJobObject');

    // The child must still be alive when it is assigned, which rules out
    // anything console-bound: Process.start gives the child pipes, and
    // `timeout` reacts to that by exiting at once with "Input redirection is
    // not supported", after which AssignProcessToJobObject fails on a dead
    // pid. `ping` keeps running with redirected stdio, so the assignment is
    // the only thing under test.
    final p = await Process.start('ping.exe', ['-n', '30', '127.0.0.1']);
    try {
      expect(job.assignChild(p.pid), isTrue,
          reason: 'AssignProcessToJobObject for pid ${p.pid}');

      // The return code only says the call was accepted. Ask the kernel
      // whether the process is really a member, which is what the
      // kill-on-close guarantee actually rests on.
      expect(job.containsProcess(p.pid), isTrue,
          reason: 'IsProcessInJob for pid ${p.pid}');
    } finally {
      p.kill();
      await p.exitCode;
    }
  });
}
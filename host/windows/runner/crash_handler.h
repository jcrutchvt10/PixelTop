#ifndef RUNNER_CRASH_HANDLER_H_
#define RUNNER_CRASH_HANDLER_H_

// Installs a top-level SEH filter that writes a minidump and a one-page
// summary (exception code + faulting module) into
// %LOCALAPPDATA%\Android Desktop\. See crash_handler.cpp.
void InstallCrashHandler();

#endif  // RUNNER_CRASH_HANDLER_H_

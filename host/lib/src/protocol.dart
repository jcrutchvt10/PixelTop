/// The host/companion wire protocol.
///
/// The prose lives in `docs/PROTOCOL.md`; the machine-checkable contract lives
/// in `protocol/fixtures/` and is replayed by `host/test/protocol_contract_test.dart`
/// and by `companion/app/src/test/java/com/androidex/companion/ProtocolContractTest.kt`.
/// Bumping [protocolVersion] on one side without the other fails both suites,
/// which is the point: the two halves ship as separate binaries.
library;

/// Protocol revision. Integer, bumped on any breaking frame change.
///
/// Must equal `version` in `protocol/fixtures/manifest.json`.
const int protocolVersion = 2;

/// Capabilities the companion advertises in `companion.hello`.
///
/// Kept here so the host can reason about what a given companion build can do
/// without string-matching at each call site.
const List<String> companionCapabilities = <String>[
  'notifications',
  'volume',
  'ping',
  'media',
  'state',
  'shell-rpc',
  'clipboard',
];

/// The first frame the host sends after the companion connects.
Map<String, Object?> hostHelloFrame() => <String, Object?>{
      'type': 'host.hello',
      'version': protocolVersion,
    };

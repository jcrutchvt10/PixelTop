from pathlib import Path

p = Path(__file__).resolve().parents[1] / "README.md"
text = p.read_text(encoding="utf-8-sig")
old = (
    "Prerequisites: Flutter 3.x (stable, Windows desktop enabled), JDK 17 (the\n"
    "companion compiles to Java 17 and AGP 8.7 requires JDK 17+), Android SDK\n"
    "(compile SDK 36), Gradle 8.9+ via the wrapper in `companion/`."
)
new = (
    "Prerequisites: Flutter 3.50+ stable (Dart 3.14+, Windows desktop enabled),\n"
    "JDK 17 (the companion compiles to Java 17 and AGP 8.7 requires JDK 17+),\n"
    "Android SDK (compile SDK 36), Gradle 8.9+ via the wrapper in `companion/`."
)
if old not in text:
    raise SystemExit("pattern not found")
p.write_text(text.replace(old, new, 1), encoding="utf-8-sig")
print("ok")
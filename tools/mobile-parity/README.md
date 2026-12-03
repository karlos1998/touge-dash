# Lokalne testy iOS i Androida

Na Macu uruchom z katalogu repozytorium:

```sh
./tools/mobile-parity/verify.py
```

Wymagane są Xcode z symulatorem iPhone’a z iOS 26 lub nowszym, Android SDK z
AVD telefonu, JDK 17, Python 3.10+ oraz FFmpeg (`brew install ffmpeg`). Skrypt
wykorzystuje gotowe emulatory lub uruchamia je lokalnie. Przy kilku urządzeniach
możesz wskazać konkretne instancje.

```sh
./tools/mobile-parity/verify.py --ios-device <UDID> --android-avd <AVD>
./tools/mobile-parity/verify.py --quick --android-serial emulator-5554
```

Pełny tryb uruchamia XCTest, testy interfejsu, analizator i próbny build Release iOS oraz testy
jednostkowe i urządzeniowe, lint i trzy warianty kompilacji Androida. Tryb
`--quick` uruchamia wspólny eksport wideo. Testy używają lokalnych imitacji
serwera i danych przejazdu oraz wersji debug na emulatorach.

Obie aplikacje eksportują ten sam MP4 według tej samej definicji przejazdu.
Raport sprawdza długość, rozdzielczość i ścieżkę audio. Porównuje też klatki
z właściwym fragmentem źródła i odczytuje prędkość z nakładki w dwóch momentach.
Kodeki mogą różnić się między platformami. Pliki MP4, wycinki klatek, wyniki
natywnych testów, zrzuty edytorów obok siebie oraz porównanie w Markdown i JSON trafiają do
`build/mobile-parity/<data-i-czas>/`. Kod wyjścia jest różny od zera, gdy wynik
porównania, wymagany scenariusz lub którakolwiek komenda testowa nie przejdzie.

Krytyczny dźwięk w trybie skupienia oraz logowanie na prawdziwe konta Apple i
Google wymagają osobnego sprawdzenia na urządzeniu. Zobacz procedurę w
[Critical Alerts](../../docs/critical-alerts.md).

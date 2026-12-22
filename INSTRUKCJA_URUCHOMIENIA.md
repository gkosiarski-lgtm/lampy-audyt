# Instrukcja zbudowania pliku APK (w 100% w chmurze, bez instalacji na PC) i konfiguracji Google Drive

## Krok 1: Zbudowanie gotowego pliku `app-release.apk` na GitHubie (ok. 4 minuty)
1. Załóż darmowe konto na [github.com](https://github.com) (jeśli jeszcze nie masz) i utwórz nowe **prywatne** repozytorium (np. `lampy-audyt-android`).
2. Rozpakuj pobrane archiwum `LampyAudyt_Android_Projekt.zip` i wgraj wszystkie pliki oraz foldery (`lib`, `.github`, `pubspec.yaml`) do tego repozytorium (przez przycisk **Add file → Upload files** w przeglądarce).
3. Po zatwierdzeniu wgrywania przejdź w repozytorium do zakładki **Actions**.
4. Kliknij workflow **Build Android APK** → **Run workflow** (albo poczekaj, aż uruchomi się automatycznie po wgraniu plików).
5. Po ok. 3–4 minutach na dole strony pojawią się **Artifacts** → pobierz **LampyAudyt-Android-APK**, rozpakuj `app-release.apk` i zainstaluj na obu telefonach (Marcin i Dominik).

---

## Krok 2: Darmowy klucz dostępu do Twojego Dysku Google (`klucz.json`)
Aby oba telefony mogły zapisywać zdjęcia i aktualizować dzienny plik Excel bez logowania OAuth:
1. Wejdź na [console.cloud.google.com](https://console.cloud.google.com) na swoim koncie Google i utwórz nowy projekt (np. `Audyt-Lamp`).
2. W menu po lewej wejdź w **APIs & Services → Library**, wyszukaj **Google Drive API** i kliknij **Enable**.
3. Wejdź w **IAM & Admin → Service Accounts** → **Create Service Account** (np. nazwa `audyt-telefon`), kliknij **Done**.
4. Wejdź w utworzone konto usługi → zakładka **Keys** → **Add Key → Create new key → JSON** → pobierze się plik `klucz.json`. Skopiuj go na oba telefony.
5. Skopiuj adres e-mail tego konta usługi (np. `audyt-telefon@audyt-lamp.iam.gserviceaccount.com`).
6. Na swoim **Dysku Google** kliknij prawym przyciskiem folder, w którym trzymasz Excela i folder na zdjęcia → **Udostępnij** → wklej ten adres e-mail jako **Edytor**.

---

## Krok 3: Pierwsze uruchomienie na telefonie
1. Otwórz aplikację **Audyt Lamp** i kliknij ikonę koła zębatego (**Ustawienia**).
2. Wpisz imię autora (`Marcin` na swoim telefonie, `Dominik` na drugim).
3. Kliknij **Dodaj czyste pliki PDF z rzutami** i wskaż 3–4 czyste pliki (np. `E-01_I~1.PDF`). Aplikacja w kilka sekund wyciągnie współrzędne wszystkich numerów `00-15-...`.
4. Wczytaj pobrany plik `klucz.json`, wklej **ID folderu** z paska adresu Dysku Google (ciąg znaków po `/folders/`) oraz **ID bazowego pliku Excela** (ciąg znaków po `/d/`).
5. Ustaw litery kolumn (np. aktywna kolumna baterii na bieżący tydzień: `H`) i kliknij **ZAPISZ USTAWIENIA I POBIERZ STAN Z EXCELA**.

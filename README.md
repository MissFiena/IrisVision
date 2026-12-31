# IrisVision

**AI-Powered Mobile Assistant with Object Detection and Text Recognition for Visually Impaired Students in Malaysia**

IrisVision is an Android app that helps blind and low-vision students move around campus and read printed learning materials. It names objects and obstacles ahead, reads signs and printed notes aloud, and works in Bahasa Melayu and English.

Surroundings and Scan Text run on the phone and work without internet.

> IrisVision assists, but does not replace, the white cane.

*Final Year Project, Bachelor of Software Engineering (Education Software), Universiti Pendidikan Sultan Idris (UPSI).*

<p>
  <img src="docs/screenshots/surroundings.png" width="240" alt="Surroundings screen: a door is detected ahead and its sign is read as Bilik 203">
  &nbsp;&nbsp;
  <img src="docs/screenshots/scan_text.png" width="240" alt="Scan Text result screen: a printed paragraph about photosynthesis in Malay, ready to be read aloud">
</p>

---

## Features

| Feature | What it does | Status |
|---|---|---|
| **Surroundings** (Kesan Sekitar) | Detects 33 object classes and reads visible text in one screen. Says whether an object is on the left, centre or right, and warns about obstacles such as stairs | ✅ Done |
| **Scan Text** (Imbas Teks) | Captures a printed page inside a guide frame, then reads it aloud paragraph by paragraph | ✅ Done |
| **Voice commands** | Opens features, changes language and speed, repeats the last message and tells the time. Accepts Malay words that the speech engine mishears | ✅ Done |
| **Bilingual voice and interface** | Switches the whole app between Bahasa Melayu and English | ✅ Done |
| **Scan history** | Saves scanned text on the phone so it can be replayed, renamed or deleted | ✅ Done |
| **Academic terms** | Shows Malay and English pairs for academic words found in a scan | ✅ Done |
| **Accessibility** | Designed for TalkBack first, with large buttons, high contrast and a dark theme | ✅ Done |
| **Account** | Sign in with email or Google, stay signed in, and delete the account at any time | ✅ Done |

---

## Results

| Test | Result |
|---|---|
| Object detection, five campus obstacles (door, drain, pole, rock, stairs) | mean mAP50 **0.842** (validation set) |
| Object detection, all 33 classes | mAP50 **0.590** (validation set) |
| Text recognition, 10 samples | average character error rate **1.46%** |
| Voice commands, with internet in a quiet room | **31 of 31** correct |
| Black-box system testing | **30 of 32** test cases passed in the first trial, **32 of 32** after two fixes |
| User acceptance testing (alpha) | one blind student completed **4 of 4** tasks, some with guidance |
| Detection time on the test phone | about **0.86 s** per frame (mean of 20 readings) |

### Known limitations

- On 27 new campus photos, the model detected the target object in 15. Poles and rocks were the weakest.
- Objects with similar shapes can be named wrongly.
- Malay voice commands need internet. The first sign in also needs internet.
- User testing so far involved one blind student.

---

## Tech stack

| Part | Technology |
|---|---|
| App | Flutter (Dart), Android 7.0 (API 24) and above |
| Object detection | YOLOv8n, trained on a custom 33-class dataset, TensorFlow Lite with XNNPACK |
| Text recognition | Google ML Kit, on the device |
| Voice output | `flutter_tts` |
| Voice input | `speech_to_text`, with phonetic and fuzzy matching for Malay |
| Local data | SQLite (`sqflite`), see [docs/database.md](docs/database.md) |
| Sign in | Firebase Authentication |
| Dataset and training | Roboflow, Google Colab, Ultralytics |

---

## Detected classes

- **Campus obstacles:** door, drain, pole, rock, stairs
- **People and vehicles:** person, bicycle, car, motorcycle, bus, truck
- **Path and street:** bench, tree, trash bin, manhole, traffic cone, traffic sign, guard rail, crosswalk
- **Classroom and daily items:** chair, dining table, backpack, bottle, potted plant, laptop, mouse, keyboard, cell phone, book, clock, scissors
- **Animals:** cat, dog

---

## Getting started

### Requirements

- Flutter SDK (stable) with Dart 3.11 or later
- Android Studio and the Android SDK
- An Android phone with a camera
- Your own Firebase project. Configuration files are not included in this repository

### Run the app

```bash
git clone -b v2 https://github.com/missfiena/IrisVision.git
cd IrisVision
flutter pub get
flutterfire configure
flutter run --release
```

In the Firebase console, turn on **Email/Password** and **Google** sign in.

For clear Malay speech, download the Malay voice in the phone's text-to-speech settings.

### Run the tests

```bash
flutter test
```

---

## Voice commands

| Action | Bahasa Melayu | English |
|---|---|---|
| Open Surroundings | "kesan sekitar" | "surroundings" |
| Open Scan Text | "imbas teks" | "scan text" |
| Open History | "sejarah" | "history" |
| Open Profile | "profil" | "profile" |
| Change language | "bahasa Inggeris" | "Malay" |
| Change speed | "lebih laju", "lebih perlahan" | "faster", "slower" |
| Repeat | "ulang" | "repeat" |
| Time | "pukul berapa" | "what time" |
| List of commands | "bantuan" | "help" |

---

## Project structure

```
lib/
├── main.dart
├── services/      # detection, OCR, voice, database, sign in, settings
├── views/         # home, surroundings, scan, history, profile, help, voice
├── widgets/       # shared interface parts
├── theme/         # colours and text styles
└── utils/
assets/            # models, labels, fonts, logo
docs/              # database design, screenshots
test/              # unit tests
```

---

## Development

The project follows an incremental prototyping model.

1. **Increment 1:** object detection
2. **Increment 2:** text recognition
3. **Increment 3:** bilingual voice assistant and database
4. **Version 2:** object detection and text reading combined in Surroundings, with obstacle guidance

The earlier app, with separate detection and scanning screens, is kept under the tag [`v1.0`](https://github.com/missfiena/IrisVision/tree/v1.0).

---

## Privacy

- Camera images and scanned text are processed on the phone and are not uploaded.
- Photos are deleted after they are processed. Scan history stays on the phone.
- Only a name and email address are stored for the account.
- Voice commands use the phone's speech engine, which may process speech online.

---

## Sustainable Development Goals

- **SDG 4:** Quality Education
- **SDG 10:** Reduced Inequalities

---

## Author

**Shafiena binti Usri**
Software Engineering student, UPSI
[@missfiena](https://github.com/missfiena)

This project was developed for academic purposes.

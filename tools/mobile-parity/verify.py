#!/usr/bin/env python3
"""Run local iOS and Android checks and compare shared video exports."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
import fcntl
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import time
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "build" / "mobile-parity"
ASSETS = ROOT / "android/app/src/androidTest/assets"
IOS_EXPORT = "SharedVideoExportTests/testSharedFixtureExportsTrimmedVideoWithShiftedTelemetry"
IOS_EDITOR = "VideoEditorUITests/testTrimsResizesAndReopensProject"
ANDROID_EXPORT = "it.letscode.tougedash.video.VideoParityInstrumentedTest"
EXPORT_TEST = "sharedFixtureExportsTrimmedVideoWithShiftedTelemetry"


def capture(*args, **kwargs):
    return subprocess.check_output(args, text=True, **kwargs).strip()


def run(command, log, *, cwd=ROOT, env=None):
    print(f"Starting {log.stem}", flush=True)
    with log.open("w") as stream:
        result = subprocess.run(command, cwd=cwd, env=env, stdout=stream, stderr=subprocess.STDOUT)
    print(f"Finished {log.stem} (exit {result.returncode})", flush=True)
    return result.returncode == 0


def iphone(requested):
    runtimes = json.loads(capture("xcrun", "simctl", "list", "devices", "available", "-j"))["devices"]
    phones = []
    for runtime, devices in reversed(list(runtimes.items())):
        version = re.search(r"\.iOS-(\d+)", runtime)
        if version and int(version[1]) >= 26:
            phones.extend(device for device in devices if device["name"].startswith("iPhone"))
    if requested:
        phones = [device for device in phones if device["udid"] == requested]
    if not phones:
        raise RuntimeError("An available iPhone simulator with iOS 26+ is required.")
    device = next((phone for phone in phones if phone["state"] == "Booted"), phones[0])
    if device["state"] != "Booted":
        subprocess.run(["xcrun", "simctl", "boot", device["udid"]], check=True)
    subprocess.run(["xcrun", "simctl", "bootstatus", device["udid"], "-b"], check=True)
    return device["udid"]


def android_emulator(sdk, serial, avd, output):
    adb = sdk / "platform-tools/adb"
    emulator = sdk / "emulator/emulator"
    if serial and not serial.startswith("emulator-"):
        raise RuntimeError("--android-serial must identify an emulator. Tests seed app data.")

    def attached():
        return [line.split()[0] for line in capture(adb, "devices").splitlines()
                if line.startswith("emulator-")]

    candidates = attached()
    if avd:
        candidates = [device for device in candidates
                      if capture(adb, "-s", device, "emu", "avd", "name").splitlines()[0] == avd]
    if not serial and len(candidates) > 1:
        raise RuntimeError("Choose a single emulator with --android-serial or --android-avd.")
    serial = serial or next(iter(candidates), None)
    if not serial:
        avds = capture(emulator, "-list-avds").splitlines()
        avd = avd or next((name for name in avds if "automotive" not in name.lower()), None)
        if avd not in avds:
            raise RuntimeError("Create a phone AVD in Android Studio or select an existing --android-avd.")
        occupied = set(attached())
        port = next(port for port in range(5554, 5683, 2) if f"emulator-{port}" not in occupied)
        serial = f"emulator-{port}"
        with (output / "emulator.log").open("w") as log:
            process = subprocess.Popen([emulator, "-avd", avd, "-port", str(port), "-no-window",
                                        "-no-audio", "-no-snapshot-save"], stdout=log,
                                       stderr=subprocess.STDOUT, start_new_session=True)
    else:
        process = None

    deadline = time.monotonic() + 180
    while time.monotonic() < deadline:
        if process and process.poll() is not None:
            raise RuntimeError(f"Emulator stopped during startup. See {output / 'emulator.log'}.")
        status = subprocess.run([adb, "-s", serial, "shell", "getprop", "sys.boot_completed"],
                                capture_output=True, text=True, timeout=10)
        if status.stdout.strip() == "1":
            return serial
        time.sleep(2)
    raise RuntimeError(f"Android emulator {serial} did not finish booting.")


def run_ios(device, output, quick):
    base = ["xcodebuild", "-project", "ios/TougeDash.xcodeproj", "-scheme", "TougeDash",
            "-destination", f"platform=iOS Simulator,id={device}",
            "-derivedDataPath", str(BUILD / "ios-derived"), "CODE_SIGNING_ALLOWED=NO"]
    target = [f"-only-testing:TougeDashTests/{IOS_EXPORT}"] if quick else []
    tests = run([*base, "-configuration", "Debug", "-parallel-testing-enabled", "NO",
                 "-resultBundlePath", str(output / "ios.xcresult"), *target, "test"], output / "ios-tests.log")
    results = {"iOS · symulator": tests}
    if not quick:
        ui = base.copy()
        ui[ui.index("TougeDash")] = "TougeDashLocalUI"
        results["iOS · interfejs"] = run([*ui, "-configuration", "Debug", "-parallel-testing-enabled", "NO",
                                           "-resultBundlePath", str(output / "ios-ui.xcresult"), "test"],
                                          output / "ios-ui.log")
        results["iOS · analiza statyczna"] = run([*base, "-configuration", "Debug", "analyze"], output / "ios-analyze.log")
        results["iOS · build Release"] = run([*base, "-configuration", "Release", "build"], output / "ios-release.log")
    return results


def run_android(sdk, serial, output, quick):
    env = os.environ | {"ANDROID_HOME": str(sdk), "ANDROID_SERIAL": serial}
    env.setdefault("JAVA_HOME", capture("/usr/libexec/java_home", "-v", "17"))
    command = ["./gradlew"]
    gradle = ROOT / "android"
    results = {}
    if not quick:
        results["Android · testy jednostkowe, lint i buildy"] = run(
            [*command, "testDebugUnitTest", "lintDebug", "assembleDebug", "assembleAutomotive", "assembleRelease"],
            output / "android-build.log", cwd=gradle, env=env)
    target = [f"-Pandroid.testInstrumentationRunnerArguments.class={ANDROID_EXPORT}#{EXPORT_TEST}"] if quick else []
    results["Android · emulator"] = run([*command, "-Pandroid.enableAdditionalTestOutput=true", "connectedDebugAndroidTest", *target],
                                        output / "android-tests.log", cwd=gradle, env=env)
    for name, folder in [("android-device-results", "outputs/androidTest-results/connected/debug"),
                         ("android-unit-results", "test-results/testDebugUnitTest"),
                         ("android-attachments", "outputs/connected_android_test_additional_output/debugAndroidTest/connected")]:
        source = gradle / "app/build" / folder
        if source.exists() and (not quick or name != "android-unit-results"):
            shutil.copytree(source, output / name)
    return results


def ios_test_results(bundle):
    if not bundle.exists():
        return {}
    def walk(nodes):
        for node in nodes:
            if node["nodeType"] == "Test Case":
                yield node["nodeIdentifier"].removesuffix("()"), node.get("result")
            yield from walk(node.get("children", []))
    data = json.loads(capture("xcrun", "xcresulttool", "get", "test-results", "tests", "--path", bundle))
    return dict(walk(data.get("testNodes", [])))


def android_test_results(output):
    results = {}
    for path in output.glob("android-*-results/**/TEST-*.xml"):
        for test in ET.parse(path).iter("testcase"):
            result = "Failed" if test.find("failure") is not None or test.find("error") is not None else (
                "Skipped" if test.find("skipped") is not None else "Passed")
            results[f"{test.attrib['classname'].split('.')[-1]}/{test.attrib['name']}"] = result
    return results


def pull_exports(output):
    attachments = output / "ios-attachments"
    capture("xcrun", "xcresulttool", "export", "attachments", "--test-id", f"{IOS_EXPORT}()",
            "--path", output / "ios.xcresult", "--output-path", attachments)
    manifest = json.loads((attachments / "manifest.json").read_text())
    videos = [item["exportedFileName"] for entry in manifest for item in entry["attachments"]
              if item["suggestedHumanReadableName"].startswith("parity-export")]
    if len(videos) != 1:
        raise RuntimeError(f"Expected one iOS export attachment, got {len(videos)}.")
    ios_video = output / "ios-export.mp4"
    android_video = output / "android-export.mp4"
    shutil.copyfile(attachments / videos[0], ios_video)
    android_attachments = list((output / "android-attachments").rglob("qa-export-parity.mp4"))
    if len(android_attachments) != 1:
        raise RuntimeError(f"Expected one Android export attachment, got {len(android_attachments)}.")
    shutil.copyfile(android_attachments[0], android_video)
    return ios_video, android_video


def probe(video):
    data = json.loads(capture("ffprobe", "-v", "error", "-show_entries",
                              "stream=codec_name,codec_type,width,height:format=duration", "-of", "json", video))
    stream = next(stream for stream in data["streams"] if stream["codec_type"] == "video")
    return {"width": stream["width"], "height": stream["height"], "codec": stream["codec_name"],
            "audio": any(stream["codec_type"] == "audio" for stream in data["streams"]),
            "duration": float(data["format"]["duration"])}


def video_frame(video, seconds):
    frame = subprocess.check_output(["ffmpeg", "-nostdin", "-v", "error", "-ss", str(seconds), "-i", video,
                                     "-frames:v", "1", "-vf", "scale=160:90", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"])
    if len(frame) != 160 * 90 * 3:
        raise ValueError(f"Unable to decode video frame at {seconds}s from {video}.")
    return frame


def alignment_readings(video, scenario):
    # Ignore the center widget and compare the underlying image against both
    # the expected source frame and plausible incorrect offsets.
    source = ASSETS / "parity-drive.mp4"
    background = [index for index in range(160 * 90 * 3)
                  if not (55 <= index // 3 % 160 < 105 and 30 <= index // 480 < 60)]
    timings = []
    start = scenario["videoStartSeconds"]
    for seconds in (0.2, 2.2):
        exported = video_frame(video, seconds)
        distances = {}
        for name, shift in (("expected", start), ("untrimmed", 0), ("early", start - .2), ("late", start + .2)):
            reference = video_frame(source, seconds + shift)
            distances[name] = sum(abs(exported[index] - reference[index]) for index in background) / len(background)
        timings.append(distances)
    return {"frameDistances": timings,
            "match": all(row["expected"] + 2 < min(row["untrimmed"], row["early"], row["late"])
                         for row in timings)}


def telemetry_readings(video, scenario, output):
    # The fixture places the speed widget in the middle of the canvas.
    offsets = (0.2, 2.2)
    frames = []
    for seconds in offsets:
        frame = output / f"{video.stem}-{seconds:.1f}.png"
        capture("ffmpeg", "-nostdin", "-v", "error", "-ss", str(seconds), "-i", video, "-frames:v", "1",
                "-vf", "crop=iw/3:ih/3:iw/3:ih/3,scale=iw*3:ih*3", frame)
        frames.append(frame)
    readings = json.loads(capture("xcrun", "swift", Path(__file__).with_name("read-text.swift"), *frames))
    expected = [round(scenario["initialSpeedKph"] + scenario["speedStepKph"] *
                      (scenario["telemetryStartSeconds"] + seconds) * 1000 / scenario["sampleIntervalMillis"])
                for seconds in offsets]
    actual = [[int(match) for line in frame for match in re.findall(r"\b\d+\b", line)] for frame in readings]
    return {"expected": expected, "recognized": readings,
            "match": all(any(abs(value - wanted) <= 1 for value in options)
                         for wanted, options in zip(expected, actual, strict=True))}


def compare_media(output):
    scenario = json.loads((ASSETS / "parity-export.json").read_text())
    source = probe(ASSETS / "parity-drive.mp4")
    ios, android = pull_exports(output)
    metrics = {"iOS": probe(ios), "Android": probe(android)}
    expected = scenario["durationSeconds"]
    checks = {}
    for platform, video in (("iOS", ios), ("Android", android)):
        result = metrics[platform]
        result["alignment"] = alignment_readings(video, scenario)
        result["speedReading"] = telemetry_readings(video, scenario, output)
        checks[f"{platform} · zgodność klatek ze źródłem"] = result["alignment"]["match"]
        checks[f"{platform} · prędkość z przesuniętej telemetrii"] = result["speedReading"]["match"]
        checks[f"{platform} · długość, rozdzielczość i dźwięk"] = (
            abs(result["duration"] - expected) <= .2 and result["audio"]
            and (result["width"], result["height"]) == (source["width"], source["height"]))
    checks["Różnica czasu eksportów ≤ 0,1 s"] = abs(metrics["iOS"]["duration"] - metrics["Android"]["duration"]) <= .1
    (output / "media.json").write_text(json.dumps(metrics, indent=2) + "\n")
    return checks


def compare_screens(output):
    screenshots = output / "ios-ui-attachments"
    capture("xcrun", "xcresulttool", "export", "attachments", "--test-id", f"{IOS_EDITOR}()",
            "--path", output / "ios-ui.xcresult", "--output-path", screenshots)
    manifest = json.loads((screenshots / "manifest.json").read_text())
    ios = next(screenshots / entry["exportedFileName"] for test in manifest for entry in test["attachments"]
               if entry["suggestedHumanReadableName"].startswith("ios-editor-portrait"))
    android = next((output / "android-attachments").rglob("android-editor-trim-and-hud.png"))
    capture("ffmpeg", "-nostdin", "-v", "error", "-i", ios, "-i", android, "-filter_complex",
            "[0:v]scale=-2:900[left];[1:v]scale=-2:900[right];[left][right]hstack", output / "editor-comparison.png")


def write_report(output, checks, ios, android, quick):
    scenarios = {
        "Przycięcie, dźwięk i przesunięta telemetria": (
            IOS_EXPORT, f"VideoParityInstrumentedTest/{EXPORT_TEST}"),
    }
    if not quick:
        scenarios |= {
            "Sesja przy awarii i jednoznacznym 401": (
                "CloudSessionRefreshTests/testUnavailableServerAndUnexpectedUnauthorizedKeepStoredSession",
                "CloudSessionRefreshTest/keepsSessionUntilApiExplicitlyRejectsIt"),
            "CAPTCHA przy niedostępnym serwerze": (
                "CloudAuthUITests/testPasswordChallengeReportsOfflineFailureAndCanBeCancelled",
                "CaptchaChallengeDialogTest/offlineChallengeOffersRetryAndDoesNotSubmitOnCancel"),
            "Próg i klasyfikacja alertu silnika": (
                "IncidentCaptureEngineTests/testNotificationEvaluatorTriggersEveryConfiguredRuleAfterItsDebounce",
                "EngineAlertNotificationTest/sustainedOverboostPostsAnAlarmButRepeatingOneFrameDoesNot"),
            "Odrzucenie wygasłej sesji": (
                "CloudSessionRefreshTests/testConfirmedInvalidRefreshTokenClearsStoredSession",
                "CloudSessionRefreshTest/keepsSessionUntilApiExplicitlyRejectsIt"),
            "Eksport bez nakładki": ("DriveVideoFeatureTests/testRendererTrimsVideoToSelectedCommonRange",
                                     "VideoParityInstrumentedTest/rawExportPreservesAudioAndDuration"),
            "Przycięcie, zmiana rozmiaru widgetu i ponowne otwarcie projektu": (
                IOS_EDITOR, "AndroidParityUiTest/trimsResizesAndReopensProject"),
        }
    rows = {name: (ios.get(left, "Missing"), android.get(right, "Missing"))
            for name, (left, right) in scenarios.items()}
    lines = ["# Lokalna weryfikacja Touge Dash", "", "| Sprawdzenie | Wynik |", "| --- | --- |"]
    lines += [f"| {name} | {'OK' if result else 'BŁĄD'} |" for name, result in checks.items()]
    lines += ["", "| Scenariusz | iOS | Android |", "| --- | --- | --- |"]
    lines += [f"| {name} | {left} | {right} |" for name, (left, right) in rows.items()]
    if (output / "editor-comparison.png").exists():
        lines += ["", "[Edytor na iOS i Androidzie](editor-comparison.png)"]
    lines += ["", f"Odczytano {len(ios)} wyników iOS i {len(android)} wyników Androida.",
              "Logi i surowe wyniki znajdują się obok raportu."]
    (output / "report.md").write_text("\n".join(lines) + "\n")
    (output / "report.json").write_text(json.dumps({"checks": checks, "scenarios": rows,
                                                     "ios": ios, "android": android}, indent=2) + "\n")
    return all(checks.values()) and all(pair == ("Passed", "Passed") for pair in rows.values())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--quick", action="store_true", help="Run only the shared video export scenario.")
    parser.add_argument("--ios-device", help="UDID of an iPhone simulator.")
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--android-serial", help="Serial of a running Android emulator.")
    selection.add_argument("--android-avd", help="Phone AVD to use or start.")
    args = parser.parse_args()
    for binary in ("xcodebuild", "xcrun", "ffprobe", "ffmpeg"):
        if not shutil.which(binary):
            parser.error(f"Missing required tool: {binary}")
    sdk = Path(os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT") or Path.home() / "Library/Android/sdk")
    BUILD.mkdir(parents=True, exist_ok=True)
    with (BUILD / ".lock").open("w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            parser.error("The mobile verification runner is already active.")
        output = BUILD / datetime.now().strftime("%Y%m%d-%H%M%S-%f")
        output.mkdir()
        print(f"Artifacts: {output}", flush=True)
        ios = iphone(args.ios_device)
        serial = android_emulator(sdk, args.android_serial, args.android_avd, output)
        with ThreadPoolExecutor(max_workers=2) as pool:
            apple = pool.submit(run_ios, ios, output, args.quick)
            google = pool.submit(run_android, sdk, serial, output, args.quick)
            checks = apple.result() | google.result()
        try:
            checks |= compare_media(output)
        except (RuntimeError, ValueError, OSError, subprocess.SubprocessError) as error:
            (output / "media-error.log").write_text(f"{error}\n")
            checks["Wspólny eksport wideo"] = False
        ios_results = ios_test_results(output / "ios.xcresult")
        if not args.quick:
            ios_results.update(ios_test_results(output / "ios-ui.xcresult"))
            try:
                compare_screens(output)
                checks["Zrzuty edytora z obu platform"] = True
            except (StopIteration, RuntimeError, ValueError, OSError, subprocess.SubprocessError) as error:
                (output / "screens-error.log").write_text(f"{error}\n")
                checks["Zrzuty edytora z obu platform"] = False
        outcome = write_report(output, checks, ios_results, android_test_results(output), args.quick)
        print(f"Report: {output / 'report.md'}")
        return 0 if outcome else 1


if __name__ == "__main__":
    raise SystemExit(main())

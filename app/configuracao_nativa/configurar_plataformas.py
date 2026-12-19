#!/usr/bin/env python3
"""Ajusta as pastas android/ e ios/ criadas pelo `flutter create`.

Rode dentro da pasta app/:   python3 configuracao_nativa/configurar_plataformas.py
- Android: permissões de microfone/rede/Bluetooth, nome do app, minSdk 24.
- iOS: aviso de uso do microfone e áudio em segundo plano.
Pode rodar várias vezes sem duplicar nada.
"""
import pathlib
import plistlib
import re

NOME_APP = "Rádio PTT"
raiz = pathlib.Path(__file__).resolve().parent.parent

# ---------- Android ----------
manifest = raiz / "android/app/src/main/AndroidManifest.xml"
if manifest.exists():
    xml = manifest.read_text(encoding="utf-8")
    permissoes = [
        "android.permission.INTERNET",
        "android.permission.RECORD_AUDIO",
        "android.permission.MODIFY_AUDIO_SETTINGS",
        "android.permission.ACCESS_NETWORK_STATE",
        "android.permission.BLUETOOTH_CONNECT",
        "android.permission.WAKE_LOCK",
    ]
    novas = "".join(
        f'    <uses-permission android:name="{p}"/>\n' for p in permissoes if p not in xml
    )
    if novas:
        xml = re.sub(r"(<manifest[^>]*>\n?)", r"\1" + novas, xml, count=1)
    xml = re.sub(r'android:label="[^"]*"', f'android:label="{NOME_APP}"', xml, count=1)
    manifest.write_text(xml, encoding="utf-8")
    print("Android: AndroidManifest.xml ajustado")

# Regras para a otimização da versão final não remover o motor de áudio (WebRTC)
proguard = raiz / "android/app/proguard-rules.pro"
if proguard.parent.exists():
    regras = "-keep class org.webrtc.** { *; }\n-keep class io.livekit.** { *; }\n-dontwarn org.webrtc.**\n"
    atual = proguard.read_text(encoding="utf-8") if proguard.exists() else ""
    if "org.webrtc" not in atual:
        proguard.write_text(atual + regras, encoding="utf-8")
    print("Android: proguard-rules.pro com regras do WebRTC")

for nome in ("build.gradle.kts", "build.gradle"):
    gradle = raiz / "android/app" / nome
    if gradle.exists():
        txt = gradle.read_text(encoding="utf-8")
        txt = re.sub(r"minSdk(Version)?\s*=?\s*flutter\.minSdkVersion",
                     lambda m: "minSdk = 24" if nome.endswith(".kts") else "minSdkVersion 24", txt)
        gradle.write_text(txt, encoding="utf-8")
        print(f"Android: {nome} com minSdk 24")

# ---------- iOS ----------
plist_path = raiz / "ios/Runner/Info.plist"
if plist_path.exists():
    with plist_path.open("rb") as f:
        plist = plistlib.load(f)
    plist["CFBundleDisplayName"] = NOME_APP
    plist["NSMicrophoneUsageDescription"] = "O microfone é usado para você falar na frequência (PTT)."
    modos = set(plist.get("UIBackgroundModes", []))
    modos.update({"audio", "voip"})
    plist["UIBackgroundModes"] = sorted(modos)
    with plist_path.open("wb") as f:
        plistlib.dump(plist, f)
    print("iOS: Info.plist ajustado")

podfile = raiz / "ios/Podfile"
if podfile.exists():
    txt = podfile.read_text(encoding="utf-8")
    txt = re.sub(r"^#?\s*platform :ios, '[\d.]+'", "platform :ios, '13.0'", txt, flags=re.M)
    # permission_handler: liberar o pedido de microfone no iOS
    if "PERMISSION_MICROPHONE" not in txt:
        txt = txt.replace(
            "flutter_additional_ios_build_settings(target)",
            "flutter_additional_ios_build_settings(target)\n"
            "    target.build_configurations.each do |config|\n"
            "      config.build_settings['GCC_PREPROCESSOR_DEFINITIONS'] ||= ['$(inherited)', 'PERMISSION_MICROPHONE=1']\n"
            "    end",
        )
    podfile.write_text(txt, encoding="utf-8")
    print("iOS: Podfile com iOS 13.0")

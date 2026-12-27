#!/usr/bin/env python3
"""Fix Flutter 3.32 build crash: "VersionUtils.mostRecentSemanticVersion,
parameter version1 is null".

Flutter 3.32's Gradle plugin reads every plugin module's ndkVersion; with
AGP 8.1.0 an unset ndkVersion is null and the version comparison crashes.
Also, plugins that declare their own AGP buildscript classpath (e.g.
file_picker 8.3.7) confuse the same validation.

This script patches all plugin build.gradle files in the pub cache:
  1. removes redundant AGP buildscript classpath blocks
  2. adds ndkVersion "26.1.10909125" where missing

Run after `flutter pub get` whenever the pub cache is cleared.
"""
import glob, re, os, sys

NDK = "26.1.10909125"
patched = []
for p in glob.glob(os.path.expanduser(
        "~/.pub-cache/hosted/pub.dev/*-*/android/build.gradle")):
    s = open(p).read()
    orig = s
    s = re.sub(
        r"buildscript\s*\{[^}]*classpath\s+'com\.android\.tools\.build:gradle:[^']*'[^}]*\}\s*",
        "", s, flags=re.S)
    if "compileSdk" in s and "ndkVersion" not in s:
        s = re.sub(r"(android\s*\{)",
                   r'\1\n    ndkVersion "%s"' % NDK, s, count=1)
    if s != orig:
        open(p, "w").write(s)
        patched.append(p.split("pub.dev/")[1].split("/")[0])
print("%d plugin build.gradle files patched" % len(patched))
for n in sorted(patched):
    print(" - " + n)

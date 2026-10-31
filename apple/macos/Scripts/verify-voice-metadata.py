#!/usr/bin/env python3
"""Validate actual plist/signature metadata, independently of manifest hashes."""
import plistlib
import sys


def main():
    mode, path = sys.argv[1:]
    with (sys.stdin.buffer if path == '-' else open(path, 'rb')) as source:
        metadata = plistlib.loads(source.read())
    if not isinstance(metadata, dict):
        raise ValueError('voice metadata must be a plist dictionary')
    keys = {
        'usage': ['NSMicrophoneUsageDescription', 'NSSpeechRecognitionUsageDescription'],
        'entitlements': ['com.apple.security.device.audio-input',
                         'com.apple.security.personal-information.speech-recognition'],
    }[mode]
    for key in keys:
        value = metadata.get(key)
        if mode == 'usage':
            valid = isinstance(value, str) and bool(value.strip())
        else:
            valid = value is True
        if not valid:
            raise ValueError(f'{key}: required nonempty string' if mode == 'usage'
                             else f'{key}: required boolean true')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, plistlib.InvalidFileException) as error:
        sys.exit(f'voice metadata: {error}')

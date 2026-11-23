//
// MediaKeyTap.swift
// ChooseMyMusicPlayer
//
// Swallow hardware media keys (keyboard / Touch Bar) via CGEvent tap while
// "ignore media keys" is on. Headset AVRCP still needs Now Playing ownership;
// this tap covers the path that bypasses Remote Command Center.
// Requires Input Monitoring; a default (filter) tap also needs Accessibility.
//

import AppKit
import ApplicationServices
import CoreGraphics

final class MediaKeyTap {
  private var tap: CFMachPort?
  private var runLoopSource: CFRunLoopSource?

  private static let systemDefinedRaw: UInt32 = 14  // NX_SYSDEFINED
  private static let mediaKeyCodes: Set<Int> = [
    16,  // NX_KEYTYPE_PLAY
    17,  // NX_KEYTYPE_NEXT
    18,  // NX_KEYTYPE_PREVIOUS
    19,  // NX_KEYTYPE_FAST
    20,  // NX_KEYTYPE_REWIND
  ]

  var hasInputMonitoringPermission: Bool {
    CGPreflightListenEventAccess()
  }

  var hasAccessibilityPermission: Bool {
    AXIsProcessTrusted()
  }

  var hasRequiredPermissions: Bool {
    hasInputMonitoringPermission && hasAccessibilityPermission
  }

  /// Trigger the system Input Monitoring prompt (does not open System Settings).
  func requestInputMonitoringPermission() {
    guard !hasInputMonitoringPermission else { return }
    CGRequestListenEventAccess()
    NSLog("ChooseMyMusicPlayer: requested Input Monitoring permission")
  }

  /// Trigger the system Accessibility prompt (does not open System Settings).
  func requestAccessibilityPermission() {
    guard !hasAccessibilityPermission else { return }
    let opts =
      [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
      as CFDictionary
    AXIsProcessTrustedWithOptions(opts)
    NSLog("ChooseMyMusicPlayer: requested Accessibility permission")
  }

  /// Request whichever permissions are still missing. Used when starting the tap.
  func requestMissingPermissions() {
    if !hasInputMonitoringPermission {
      requestInputMonitoringPermission()
    }
    if !hasAccessibilityPermission {
      requestAccessibilityPermission()
    }
  }

  @discardableResult
  func start() -> Bool {
    stop()

    if !hasRequiredPermissions {
      requestMissingPermissions()
      return false
    }

    let mask = CGEventMask(1 << Self.systemDefinedRaw)
    let callback: CGEventTapCallBack = { _, type, event, refcon in
      guard let refcon else {
        return Unmanaged.passUnretained(event)
      }
      let tap = Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue()
      return tap.handle(type: type, event: event)
    }
    let userInfo = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())

    let created =
      CGEvent.tapCreate(
        tap: .cghidEventTap,
        place: .headInsertEventTap,
        options: .defaultTap,
        eventsOfInterest: mask,
        callback: callback,
        userInfo: userInfo
      )
      ?? CGEvent.tapCreate(
        tap: .cgSessionEventTap,
        place: .headInsertEventTap,
        options: .defaultTap,
        eventsOfInterest: mask,
        callback: callback,
        userInfo: userInfo
      )

    guard let created else {
      NSLog("ChooseMyMusicPlayer: CGEvent.tapCreate failed with permissions granted")
      requestMissingPermissions()
      return false
    }

    tap = created
    runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
    if let runLoopSource {
      CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
    }
    CGEvent.tapEnable(tap: created, enable: true)
    NSLog("ChooseMyMusicPlayer: media key tap enabled")
    return true
  }

  func stop() {
    if let tap {
      CGEvent.tapEnable(tap: tap, enable: false)
    }
    if let runLoopSource {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
    }
    runLoopSource = nil
    tap = nil
  }

  private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      if let tap {
        CGEvent.tapEnable(tap: tap, enable: true)
      }
      return Unmanaged.passUnretained(event)
    }

    guard type.rawValue == Self.systemDefinedRaw,
      let nsEvent = NSEvent(cgEvent: event),
      nsEvent.subtype.rawValue == 8
    else {
      return Unmanaged.passUnretained(event)
    }

    let keyCode = (nsEvent.data1 & 0xFFFF_0000) >> 16
    guard Self.mediaKeyCodes.contains(keyCode) else {
      return Unmanaged.passUnretained(event)
    }

    // Tap is only started while ignore-media-key mode is on.
    // Swallow both key-down and key-up so play/pause never reaches the player.
    return nil
  }
}

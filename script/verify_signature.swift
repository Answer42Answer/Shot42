import Foundation
import Security

// Read the effective entitlements using Security.framework. Newer toolchains
// can store only the DER form, which codesign --xml cannot extract.
let url = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
var code: SecStaticCode?
var details: CFDictionary?
guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &code) == errSecSuccess,
  let code, SecCodeCopySigningInformation(code, flags, &details) == errSecSuccess,
  let signature = details as? [String: Any],
  let options = signature[kSecCodeInfoFlags as String] as? UInt32,
  options & SecCodeSignatureFlags.runtime.rawValue != 0,
  let rights = signature[kSecCodeInfoEntitlementsDict as String] as? [String: Bool],
  rights == [
    "com.apple.security.device.audio-input": true,
    "com.apple.security.device.camera": true,
  ]
else {
  FileHandle.standardError.write(Data("强化运行时或音视频输入授权校验失败。\n".utf8))
  exit(1)
}

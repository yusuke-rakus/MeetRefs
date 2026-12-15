import AppKit
import Darwin
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let args = CommandLine.arguments
guard args.count == 4, ["build", "install"].contains(args[1]) else {
    fail("macOS/install.swift の引数が不正です。")
}
let copy = args[2]
let target = args[3]
let identifier = "com.yusukematsumoto.meetdocs"
guard Bundle(path: copy)?.bundleIdentifier == identifier else { fail("作成したアプリの識別子が不正です。") }
if args[1] == "install", !NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty {
    fail("Meet Docs を終了してから、もう一度 mise run install を実行してください。")
}

var info = stat()
let exists = lstat(target, &info) == 0
if exists {
    guard (info.st_mode & S_IFMT) == S_IFDIR, Bundle(path: target)?.bundleIdentifier == identifier else {
        fail("同名の別の項目があるため配置できません。\n\(target)")
    }
} else if errno != ENOENT {
    fail("配置先を確認できません。\n\(target)")
}

let flag = UInt32(exists ? RENAME_SWAP : RENAME_EXCL)
guard renamex_np(copy, target, flag) == 0 else {
    fail("アプリを配置できませんでした。\n\(String(cString: strerror(errno)))")
}

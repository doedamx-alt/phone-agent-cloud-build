import Foundation
import CoreBluetooth

enum MouseProtocol {
    static let service = CBUUID(string: "A1000001-7A3B-4F45-9F11-123456789ABC")
    static let command = CBUUID(string: "A1000002-7A3B-4F45-9F11-123456789ABC")
    static let status = CBUUID(string: "A1000003-7A3B-4F45-9F11-123456789ABC")
    static let taskIndicator = CBUUID(string: "A1000004-7A3B-4F45-9F11-123456789ABC")
    // 犀客 X1 固件（main/phone_agent/phone_agent_ble.c，GATT 服务 A1000001）的语音联动通道：
    // A1000005 由 X1 notify/read 下发任务与暂停/继续/停止指令；A1000006 由 App 写回执。
    // 两条特征在 X1 上均要求已加密连接（配对后可用）。
    static let phoneTask = CBUUID(string: "A1000005-7A3B-4F45-9F11-123456789ABC")
    static let phoneReply = CBUUID(string: "A1000006-7A3B-4F45-9F11-123456789ABC")
    enum TaskIndicator: UInt8 { case idle = 0, running = 1, failed = 2, completed = 3 }
    static let hid = CBUUID(string: "1812")

    /// X1 → App（A1000005 notify/read 负载）
    /// 布局：0x01 | action(1=start 2=pause 3=resume 4=stop) | session(4 字节小端) | 任务文本(UTF-8，仅 start 携带，≤384 字节)
    struct PhoneTask {
        enum Action: UInt8 { case start = 1, pause = 2, resume = 3, stop = 4 }
        let action: Action
        let session: UInt32
        let text: String
        init?(_ data: Data) {
            let bytes = [UInt8](data)
            guard bytes.count >= 6, bytes[0] == 1, let action = Action(rawValue: bytes[1]) else { return nil }
            self.action = action
            session = UInt32(bytes[2]) | UInt32(bytes[3]) << 8 | UInt32(bytes[4]) << 16 | UInt32(bytes[5]) << 24
            let payload = bytes.count > 6 ? Data(bytes[6...]) : Data()
            text = (String(data: payload, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// App → X1（A1000006 write 负载：0x01 | session(4 字节小端) | type | 可选说明文本；session 必须等于 X1 最近一次下发的值）
    /// 回执类型直接决定 X1 的状态机与 status 查询结果：
    /// 1 accepted：G[0] 保持 4，status 返回 accepted；2 failed：G[0]=6；3 running：G[0]=5；4 completed：G[0]=7；5 rejected：G[0]=6 并释放任务缓冲。
    enum PhoneReply: UInt8 {
        case accepted = 1
        case failed = 2
        case running = 3
        case completed = 4
        case rejected = 5
    }
    static func phoneReplyPacket(_ reply: PhoneReply, session: UInt32, note: String = "") -> Data {
        var data = Data([1,
                         UInt8(truncatingIfNeeded: session),
                         UInt8(truncatingIfNeeded: session >> 8),
                         UInt8(truncatingIfNeeded: session >> 16),
                         UInt8(truncatingIfNeeded: session >> 24),
                         reply.rawValue])
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { data.append(contentsOf: Array(trimmed.utf8.prefix(160))) }
        return data
    }

    enum Operation: UInt8 { case report = 1, click = 2, release = 3, keyboard = 4 }
    static func packet(_ op: Operation, sequence: UInt16, buttons: UInt8 = 0,
                       x: Int = 0, y: Int = 0, wheel: Int = 0, delay: UInt16 = 0) -> Data {
        func signed(_ v: Int) -> UInt8 { UInt8(bitPattern: Int8(max(-127, min(127, v)))) }
        return Data([1, op.rawValue, UInt8(truncatingIfNeeded: sequence), UInt8(sequence >> 8),
                     buttons & 7, signed(x), signed(y), signed(wheel),
                     UInt8(truncatingIfNeeded: delay), UInt8(delay >> 8)])
    }
    static func movementPacket(sequence: UInt16, buttons: UInt8, x: Int, y: Int,
                               reports: Int, intervalMS: Int) -> Data {
        let dx = UInt16(bitPattern: Int16(x)), dy = UInt16(bitPattern: Int16(y))
        func low(_ value: UInt16) -> UInt8 { UInt8(truncatingIfNeeded: value) }
        func high(_ value: UInt16) -> UInt8 { UInt8(value >> 8) }
        return Data([2, 5, low(sequence), high(sequence), buttons,
                     low(dx), high(dx), low(dy), high(dy),
                     low(UInt16(reports)), high(UInt16(reports)),
                     low(UInt16(intervalMS)), high(UInt16(intervalMS)), 0])
    }
    struct Status {
        let flags: UInt8
        let buttons: UInt8
        let error: UInt8
        let sequence: UInt16
        let keyboardAvailable: Bool
        let keyboardSupported: Bool
        let capsLock: Bool
        let bufferedMotionAvailable: Bool
        init?(_ data: Data) {
            let p = Array(data)
            guard p.count == 8, p[0] == 1 else { return nil }
            flags = p[1]; buttons = p[2]; error = p[3]
            sequence = UInt16(p[4]) | UInt16(p[5]) << 8
            keyboardAvailable = p[6] & 2 != 0 && p[7] & 1 != 0
            keyboardSupported = p[6] & 1 != 0 && p[7] & 1 != 0
            capsLock = p[7] & 2 != 0
            bufferedMotionAvailable = p[6] & 4 != 0 && p[7] & 1 != 0
        }
        var encrypted: Bool { flags & 2 != 0 }
        var hidSubscribed: Bool { flags & 4 != 0 }
        var busy: Bool { flags & 8 != 0 }
        var suspended: Bool { flags & 16 != 0 }
        var bootMode: Bool { flags & 32 != 0 }
        var ready: Bool { flags & 7 == 7 && !suspended }
    }
}

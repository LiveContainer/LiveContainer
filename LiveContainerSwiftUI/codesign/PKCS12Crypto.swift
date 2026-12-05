//
// PKCS#12 PBE and key derivation adapted from CodeSignKit by Magesh K (AGPL-3.0).
// https://github.com/mahee96/CodeSignKit/tree/d0c67710fda9a2646b9e829cb2cf443892728371
//

import CommonCrypto
import CryptoKit
import Foundation
import SwiftASN1

struct PKCS12Password {
    let utf8: [CChar]
    let legacy: Data

    init(_ password: String, terminatesLegacyPassword: Bool = true) {
        utf8 = Array(password.utf8CString)
        var utf16 = password.utf16.map(\.bigEndian)
        if terminatesLegacyPassword { utf16.append(0) }
        legacy = utf16.withUnsafeBytes { Data($0) }
    }
}

extension PKCS12Parser {
    static func decrypt(_ ciphertext: Data, algorithm: ASN1Node, password: PKCS12Password) throws -> Data {
        let (oid, parameters) = try algorithm.algorithmIdentifier()
        guard let parameters else { throw PKCS12Error.invalidStructure }

        let cipher: CBCCipher
        var key: Data
        let iv: Data
        if oid == "1.2.840.113549.1.5.13" { // PBES2
            let fields = try parameters.sequence(minimum: 2)
            let (kdfOID, kdfParameters) = try fields[0].algorithmIdentifier()
            guard kdfOID == "1.2.840.113549.1.5.12", let kdfParameters else {
                throw PKCS12Error.unsupportedFormat
            }
            let kdf = try kdfParameters.sequence(minimum: 2)
            let (cipherOID, cipherParameters) = try fields[1].algorithmIdentifier()
            switch cipherOID {
            case "2.16.840.1.101.3.4.1.2": cipher = .aes128
            case "2.16.840.1.101.3.4.1.22": cipher = .aes192
            case "2.16.840.1.101.3.4.1.42": cipher = .aes256
            case "1.2.840.113549.3.7": cipher = .tripleDES
            default: throw PKCS12Error.unsupportedFormat
            }
            guard let cipherParameters else { throw PKCS12Error.invalidStructure }
            iv = try cipherParameters.octets()

            var optionalFields = kdf.dropFirst(2)
            if let length = optionalFields.first, length.identifier == .integer {
                guard try Int(berEncoded: length) == cipher.keyLength else { throw PKCS12Error.invalidStructure }
                optionalFields = optionalFields.dropFirst()
            }
            guard optionalFields.count <= 1 else { throw PKCS12Error.invalidStructure }
            let prf = try optionalFields.first.map { try Digest(prfOID: $0.algorithmIdentifier().0) } ?? .sha1
            key = try pbkdf2(password: password, salt: kdf[0].octets(),
                             rounds: iterations(kdf[1]), length: cipher.keyLength, prf: prf)
        } else {
            switch oid {
            case "1.2.840.113549.1.12.1.3": cipher = .tripleDES
            case "1.2.840.113549.1.12.1.4": cipher = .twoKeyTripleDES
            case "1.2.840.113549.1.12.1.5": cipher = .rc2_128
            case "1.2.840.113549.1.12.1.6": cipher = .rc2_40
            default: throw PKCS12Error.unsupportedFormat
            }
            let fields = try parameters.sequence(minimum: 2)
            let salt = try fields[0].octets()
            let rounds = try iterations(fields[1])
            key = derivePKCS12Key(id: 1, password: password.legacy, salt: salt, rounds: rounds,
                                  length: cipher.keyLength, using: Insecure.SHA1.self)
            iv = derivePKCS12Key(id: 2, password: password.legacy, salt: salt, rounds: rounds,
                                 length: cipher.blockSize, using: Insecure.SHA1.self)
            if cipher == .twoKeyTripleDES {
                let firstComponent = key.prefix(8)
                key.append(firstComponent)
            }
        }

        guard iv.count == cipher.blockSize, !ciphertext.isEmpty, ciphertext.count.isMultiple(of: cipher.blockSize) else {
            throw PKCS12Error.invalidStructure
        }

        var plaintext = Data(count: ciphertext.count)
        var written = 0
        let status = key.withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                ciphertext.withUnsafeBytes { input in
                    plaintext.withUnsafeMutableBytes { output in
                        CCCrypt(CCOperation(kCCDecrypt), cipher.algorithm, CCOptions(kCCOptionPKCS7Padding),
                                keyBytes.baseAddress, keyBytes.count, ivBytes.baseAddress,
                                input.baseAddress, input.count, output.baseAddress, output.count, &written)
                    }
                }
            }
        }
        if status == kCCDecodeError { throw PKCS12Error.authenticationFailed }
        guard status == kCCSuccess else { throw PKCS12Error.cryptoFailure(status) }
        plaintext.count = written
        return plaintext
    }

    static func verifyMAC(_ node: ASN1Node, message: Data, password: PKCS12Password) throws {
        let fields = try node.sequence(minimum: 2)
        guard fields.count <= 3 else { throw PKCS12Error.invalidStructure }
        let info = try fields[0].sequence(minimum: 2)
        let oid = try info[0].algorithmIdentifier().0
        let digest = try Digest(macOID: oid)
        let expected = try info[1].octets()
        let salt = try fields[1].octets()
        let rounds = try fields.count == 3 ? iterations(fields[2]) : 1

        func matches<H: HashFunction>(using hash: H.Type) -> Bool {
            let key = derivePKCS12Key(id: 3, password: password.legacy, salt: salt,
                                      rounds: rounds, length: H.Digest.byteCount, using: hash)
            return HMAC<H>.isValidAuthenticationCode(expected, authenticating: message, using: SymmetricKey(data: key))
        }

        let valid: Bool
        switch digest {
        case .sha1: valid = matches(using: Insecure.SHA1.self)
        case .sha224:
            let key = derivePKCS12Key(id: 3, password: password.legacy, salt: salt,
                                      rounds: rounds, length: Int(CC_SHA224_DIGEST_LENGTH), blockSize: Int(CC_SHA224_BLOCK_BYTES)) { data in
                var digest = Data(count: Int(CC_SHA224_DIGEST_LENGTH))
                digest.withUnsafeMutableBytes { output in
                    data.withUnsafeBytes { input in
                        _ = CC_SHA224(input.baseAddress, CC_LONG(input.count), output.bindMemory(to: UInt8.self).baseAddress)
                    }
                }
                return digest
            }
            var actual = Data(count: Int(CC_SHA224_DIGEST_LENGTH))
            actual.withUnsafeMutableBytes { output in
                key.withUnsafeBytes { keyBytes in
                    message.withUnsafeBytes { messageBytes in
                        CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA224), keyBytes.baseAddress, keyBytes.count,
                               messageBytes.baseAddress, messageBytes.count, output.baseAddress)
                    }
                }
            }
            valid = expected.count == actual.count && zip(actual, expected).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
        case .sha256: valid = matches(using: SHA256.self)
        case .sha384: valid = matches(using: SHA384.self)
        case .sha512: valid = matches(using: SHA512.self)
        }
        guard valid else { throw PKCS12Error.authenticationFailed }
    }

    private static func iterations(_ node: ASN1Node) throws -> UInt32 {
        let value = try UInt32(berEncoded: node)
        guard (1...10_000_000).contains(value) else { throw PKCS12Error.invalidStructure }
        return value
    }

    private static func pbkdf2(password: PKCS12Password, salt: Data, rounds: UInt32,
                               length: Int, prf: Digest) throws -> Data {
        var key = Data(count: length)
        let status = password.utf8.withUnsafeBufferPointer { passwordBytes in
            salt.withUnsafeBytes { saltBytes in
                key.withUnsafeMutableBytes { output in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes.baseAddress, passwordBytes.count - 1,
                                         saltBytes.bindMemory(to: UInt8.self).baseAddress, saltBytes.count,
                                         prf.commonCryptoPRF, rounds, output.bindMemory(to: UInt8.self).baseAddress, output.count)
                }
            }
        }
        guard status == kCCSuccess else { throw PKCS12Error.cryptoFailure(status) }
        return key
    }

    // RFC 7292 Appendix B. PKCS#12 diversifies the legacy key, IV and MAC key independently.
    private static func derivePKCS12Key<H: HashFunction>(id: UInt8, password: Data, salt: Data,
                                                         rounds: UInt32, length: Int, using hash: H.Type) -> Data {
        derivePKCS12Key(id: id, password: password, salt: salt, rounds: rounds, length: length,
                        blockSize: H.blockByteCount) { Data(H.hash(data: $0)) }
    }

    private static func derivePKCS12Key(id: UInt8, password: Data, salt: Data, rounds: UInt32,
                                        length: Int, blockSize: Int, hash: (Data) -> Data) -> Data {
        func extended(_ input: Data) -> Data {
            guard !input.isEmpty else { return Data() }
            let length = ((input.count + blockSize - 1) / blockSize) * blockSize
            return Data((0..<length).map { input[$0 % input.count] })
        }

        let diversifier = Data(repeating: id, count: blockSize)
        var input = extended(salt) + extended(password)
        var derived = Data()
        while derived.count < length {
            var digest = hash(diversifier + input)
            for _ in 1..<rounds {
                digest = hash(digest)
            }
            derived.append(digest)
            if derived.count >= length { break }

            // I_j = (I_j + B + 1) mod 2^(8v).
            for start in stride(from: 0, to: input.count, by: blockSize) {
                var carry: UInt16 = 1
                for offset in (0..<blockSize).reversed() {
                    let sum = UInt16(input[start + offset]) + UInt16(digest[offset % digest.count]) + carry
                    input[start + offset] = UInt8(truncatingIfNeeded: sum)
                    carry = sum >> 8
                }
            }
        }
        return Data(derived.prefix(length))
    }
}

private enum CBCCipher {
    case aes128, aes192, aes256, tripleDES, twoKeyTripleDES, rc2_128, rc2_40

    var algorithm: CCAlgorithm {
        switch self {
        case .aes128, .aes192, .aes256: return CCAlgorithm(kCCAlgorithmAES)
        case .tripleDES, .twoKeyTripleDES: return CCAlgorithm(kCCAlgorithm3DES)
        case .rc2_128, .rc2_40: return CCAlgorithm(kCCAlgorithmRC2)
        }
    }

    var keyLength: Int {
        switch self {
        case .aes128, .twoKeyTripleDES, .rc2_128: return 16
        case .aes192, .tripleDES: return 24
        case .aes256: return 32
        case .rc2_40: return 5
        }
    }

    var blockSize: Int { algorithm == CCAlgorithm(kCCAlgorithmAES) ? 16 : 8 }
}

private enum Digest {
    case sha1, sha224, sha256, sha384, sha512

    init(prfOID: ASN1ObjectIdentifier) throws {
        switch prfOID {
        case "1.2.840.113549.2.7": self = .sha1
        case "1.2.840.113549.2.8": self = .sha224
        case "1.2.840.113549.2.9": self = .sha256
        case "1.2.840.113549.2.10": self = .sha384
        case "1.2.840.113549.2.11": self = .sha512
        default: throw PKCS12Error.unsupportedFormat
        }
    }

    init(macOID: ASN1ObjectIdentifier) throws {
        switch macOID {
        case "1.3.14.3.2.26": self = .sha1
        case "2.16.840.1.101.3.4.2.4": self = .sha224
        case "2.16.840.1.101.3.4.2.1": self = .sha256
        case "2.16.840.1.101.3.4.2.2": self = .sha384
        case "2.16.840.1.101.3.4.2.3": self = .sha512
        default: throw PKCS12Error.unsupportedFormat
        }
    }

    var commonCryptoPRF: CCPseudoRandomAlgorithm {
        switch self {
        case .sha1: return CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1)
        case .sha224: return CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA224)
        case .sha256: return CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256)
        case .sha384: return CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA384)
        case .sha512: return CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512)
        }
    }
}

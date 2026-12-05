//
// Adapted from CodeSignKit by Magesh K (AGPL-3.0).
// https://github.com/mahee96/CodeSignKit/tree/d0c67710fda9a2646b9e829cb2cf443892728371
//

import CryptoKit
import Foundation
import Security
import SwiftASN1

@objc(LCPKCS12Parser)
final class PKCS12Parser: NSObject {
    @objc(identityWithData:password:error:)
    static func identity(with data: Data, password: String) throws -> SecIdentity {
        // Some exporters encode the empty legacy password without the two-byte terminator.
        do {
            return try parse(data, password: PKCS12Password(password))
        } catch PKCS12Error.authenticationFailed where password.isEmpty {
            return try parse(data, password: PKCS12Password(password, terminatesLegacyPassword: false))
        }
    }

    private static func parse(_ data: Data, password: PKCS12Password) throws -> SecIdentity {
        let pfx = try BER.parse(Array(data)).sequence()
        guard (2...3).contains(pfx.count), try Int(berEncoded: pfx[0]) == 3 else {
            throw PKCS12Error.invalidStructure
        }

        let authSafe = try contentInfo(pfx[1])
        guard authSafe.type == "1.2.840.113549.1.7.1" else { throw PKCS12Error.unsupportedFormat }
        let authenticatedSafe = try authSafe.content.octets()
        if pfx.count == 3 {
            try verifyMAC(pfx[2], message: authenticatedSafe, password: password)
        }

        var keys: [SecKey] = []
        var certificates: [SecCertificate] = []
        for entry in try BER.parse(Array(authenticatedSafe)).sequence() {
            let safe = try contentInfo(entry)
            let bagData: Data
            switch safe.type {
            case "1.2.840.113549.1.7.1": // data
                bagData = try safe.content.octets()
            case "1.2.840.113549.1.7.6": // encryptedData
                let encryptedData = try safe.content.sequence(minimum: 2)
                let encryptedContent = try encryptedData[1].sequence(minimum: 3)
                bagData = try decrypt(encryptedContent[2].octets(tag: .pkcs12Content),
                                      algorithm: encryptedContent[1], password: password)
            default:
                continue
            }
            try readBags(BER.parse(Array(bagData)), password: password, keys: &keys, certificates: &certificates)
        }

        for key in keys {
            for certificate in certificates {
                if let identity = SecIdentityCreate(nil, certificate, key) {
                    return identity
                }
            }
        }
        throw PKCS12Error.noMatchingIdentity
    }

    private static func contentInfo(_ node: ASN1Node) throws -> (type: ASN1ObjectIdentifier, content: ASN1Node) {
        let fields = try node.sequence(minimum: 2)
        return (try ASN1ObjectIdentifier(berEncoded: fields[0]), try fields[1].explicitContent())
    }

    private static func readBags(_ node: ASN1Node, password: PKCS12Password, keys: inout [SecKey],
                                 certificates: inout [SecCertificate]) throws {
        for bag in try node.sequence() {
            let fields = try bag.sequence(minimum: 2)
            let type = try ASN1ObjectIdentifier(berEncoded: fields[0])
            let value = try fields[1].explicitContent()
            switch type {
            case "1.2.840.113549.1.12.10.1.1": // keyBag
                if let key = try privateKey(value) { keys.append(key) }
            case "1.2.840.113549.1.12.10.1.2": // pkcs8ShroudedKeyBag
                let info = try value.sequence(minimum: 2)
                let encoded = try decrypt(info[1].octets(), algorithm: info[0], password: password)
                guard let node = try? BER.parse(Array(encoded)) else { throw PKCS12Error.authenticationFailed }
                if let key = try privateKey(node) { keys.append(key) }
            case "1.2.840.113549.1.12.10.1.3": // certBag
                let info = try value.sequence(minimum: 2)
                if try ASN1ObjectIdentifier(berEncoded: info[0]) == "1.2.840.113549.1.9.22.1",
                   let cert = SecCertificateCreateWithData(nil, try info[1].explicitContent().octets() as CFData) {
                    certificates.append(cert)
                }
            case "1.2.840.113549.1.12.10.1.6": // safeContentsBag
                try readBags(value, password: password, keys: &keys, certificates: &certificates)
            default:
                continue
            }
        }
    }

    private static func privateKey(_ node: ASN1Node) throws -> SecKey? {
        let fields = try node.sequence(minimum: 3)
        // Accept a bare RSA PKCS#1 key as well as the usual PKCS#8 PrivateKeyInfo.
        if fields[1].identifier == .integer {
            return try importKey(Data(node.encodedBytes), type: kSecAttrKeyTypeRSA)
        }

        let (oid, parameters) = try fields[1].algorithmIdentifier()
        let key = try fields[2].octets()
        switch oid {
        case "1.2.840.113549.1.1.1":
            return try importKey(key, type: kSecAttrKeyTypeRSA)
        case "1.2.840.10045.2.1":
            guard let parameters else { throw PKCS12Error.unsupportedFormat }
            let scalar = try BER.parse(Array(key)).sequence(minimum: 2)[1].octets()
            let curve = try ASN1ObjectIdentifier(berEncoded: parameters)
            let representation: Data
            switch curve {
            case "1.2.840.10045.3.1.7":
                representation = try P256.Signing.PrivateKey(rawRepresentation: scalar).x963Representation
            case "1.3.132.0.34":
                representation = try P384.Signing.PrivateKey(rawRepresentation: scalar).x963Representation
            case "1.3.132.0.35":
                representation = try P521.Signing.PrivateKey(rawRepresentation: scalar).x963Representation
            default:
                return nil
            }
            return try importKey(representation, type: kSecAttrKeyTypeECSECPrimeRandom)
        default:
            return nil
        }
    }

    private static func importKey(_ data: Data, type: CFString) throws -> SecKey {
        let attributes = [kSecAttrKeyType as String: type, kSecAttrKeyClass as String: kSecAttrKeyClassPrivate] as CFDictionary
        var error: Unmanaged<CFError>?
        if let key = SecKeyCreateWithData(data as CFData, attributes, &error) {
            return key
        }
        if let error { throw error.takeRetainedValue() }
        throw PKCS12Error.invalidStructure
    }
}

enum PKCS12Error: LocalizedError {
    case invalidStructure
    case unsupportedFormat
    case authenticationFailed
    case noMatchingIdentity
    case cryptoFailure(Int32)

    var errorDescription: String? {
        switch self {
        case .invalidStructure: return "Invalid PKCS#12 structure."
        case .unsupportedFormat: return "Unsupported PKCS#12 format or encryption algorithm."
        case .authenticationFailed: return "The PKCS#12 password is incorrect or the file is damaged."
        case .noMatchingIdentity: return "No certificate matches a supported private key in the PKCS#12 file."
        case .cryptoFailure(let status): return "PKCS#12 cryptographic operation failed (status \(status))."
        }
    }
}

extension ASN1Identifier {
    fileprivate static let pkcs12Content = ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific)
}

extension ASN1Node {
    func sequence(minimum: Int = 0) throws -> [ASN1Node] {
        guard identifier == .sequence, case .constructed(let children) = content else {
            throw PKCS12Error.invalidStructure
        }
        let fields = Array(children)
        guard fields.count >= minimum else { throw PKCS12Error.invalidStructure }
        return fields
    }

    func octets(tag: ASN1Identifier = .octetString) throws -> Data {
        Data(try ASN1OctetString(berEncoded: self, withIdentifier: tag).bytes)
    }

    func algorithmIdentifier() throws -> (ASN1ObjectIdentifier, ASN1Node?) {
        let fields = try sequence(minimum: 1)
        guard fields.count <= 2 else { throw PKCS12Error.invalidStructure }
        return (try ASN1ObjectIdentifier(berEncoded: fields[0]), fields.count == 2 ? fields[1] : nil)
    }

    fileprivate func explicitContent() throws -> ASN1Node {
        guard identifier == .pkcs12Content, case .constructed(let children) = content else {
            throw PKCS12Error.invalidStructure
        }
        var iterator = children.makeIterator()
        guard let content = iterator.next(), iterator.next() == nil else { throw PKCS12Error.invalidStructure }
        return content
    }
}

import Foundation
import Security

/// One explicit default for the next launch. Store the endpoint and token
/// together so a change to a preferences file cannot retarget a saved key.
struct SavedAPI {
    static let standard = SavedAPI(service:"local.tandem.mac.api-profile.v1")
    let service:String
    private struct Profile:Codable {
        let endpoint,model,key:String
    }

    private var query:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:service,
         kSecAttrAccount as String:"default",
         kSecAttrSynchronizable as String:false]
    }

    static func encode(_ provider:Provider) throws -> Data {
        try provider.validate()
        guard !provider.local,!provider.key.isEmpty else {throw Problem("Enter an API key before saving.")}
        return try JSONEncoder().encode(Profile(endpoint:provider.endpoint,model:provider.model,key:provider.key))
    }
    static func decode(_ data:Data) throws -> Provider {
        let record=try JSONDecoder().decode(Profile.self,from:data)
        let provider=Provider(endpoint:record.endpoint,model:record.model,key:record.key)
        try provider.validate()
        guard !provider.key.isEmpty else {throw Problem("Missing saved API key.")}
        return provider
    }

    func load() throws -> Provider? {
        var request=query
        request[kSecReturnData as String]=true
        request[kSecMatchLimit as String]=kSecMatchLimitOne
        var result:CFTypeRef?
        let status=SecItemCopyMatching(request as CFDictionary,&result)
        if status==errSecItemNotFound {return nil}
        guard status==errSecSuccess,let data=result as? Data else {throw Problem("Keychain read failed.")}
        return try Self.decode(data)
    }

    func save(_ provider:Provider) throws {
        let payload=try Self.encode(provider)
        var record=query
        record[kSecAttrLabel as String]="OpenSkyDive · API configuration"
        record[kSecValueData as String]=payload
        var status=SecItemAdd(record as CFDictionary,nil)
        if status==errSecDuplicateItem {
            status=SecItemUpdate(query as CFDictionary,[kSecValueData as String:payload] as CFDictionary)
        }
        guard status==errSecSuccess else {throw Problem("Could not save the API configuration in Keychain.")}
    }

    func remove() throws {
        let status=SecItemDelete(query as CFDictionary)
        guard status==errSecSuccess || status==errSecItemNotFound else {throw Problem("Keychain removal failed.")}
    }
}

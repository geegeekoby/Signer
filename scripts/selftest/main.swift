// CI self-test for Assign's SRP / BigUInt code (built with swiftc on the macOS runner).
import Foundation
import CryptoKit

/// Plain hex decode: keeps leading zero bytes (salts and B can start with 00).
func hexBytes(_ s: String) -> [UInt8] {
	var out: [UInt8] = []
	var i = s.startIndex
	while i < s.endIndex { let j = s.index(i, offsetBy: 2); out.append(UInt8(s[i..<j], radix: 16)!); i = j }
	return out
}
func check(_ name: String, _ ok: Bool) { print((ok ? "PASS " : "FAIL ") + name); if !ok { exit(1) } }

let x = BigUInt(hex: "f246ef76f2b409e6230e23464616f2c141b7f5a1a53c4056c68dc398e6e7119b82c3add8fd7153fc26f72dcd9132916992565ab9b460486d88e6a1939b1a1551517ac67e91b3ef03189fb8461b1884c957789c2970ac246b661155fdffc2d72621c5fea119b31452f8bebe7df52a4231322b40596879cab0e732b5d0a55c4688eec01b985ea850919a278d1f3048cb320beaef3b889d251e722b52c31a8b708bd1fbc3a5da0a6f1c6b2cddcf56d58d017cb7171c4d0a19d9a69303552f85fb89de7d0d5afa8f363df58952a2c97bd5c5b1027c1e68594fedef1fc7bd8b4c181abe55d1b46f877d308bbae39ab8fb5f86da6534e2c650dd3e89614944e004767827aeb2a9441d86d03e0c161aa3d345731cb95b8a15e0198a613c6989200d56117fc754371bdbcc95cf0cb0c5e51195801b4344146207ab9ab2277222172e8ea6c03e3db4c6b1e8545ee2e3ede526f9ab5621afab5d089cc4cdec5b9871564fab7d3f9cff185ea57477ce1e4e553f8985fd1eebfb2d7f6b")!
let m = BigUInt(hex: "5cc490497459b2416d2397d48306c31049eb4c559af2afc509cb34528d27e198668e231298cafcd0dc91fa1dd5526092d679d2f65a6e1ae22e4d371baf25523536903b6cd0e85b35ad43536662f4876ff597d565367eca382f78d105f9272c499b4f4a0662fe744c32e34d31178c679ab4196e45f2392adfd2bc97ac5d5181672e4792bc3fbd69f19e892956b337a2ec59b3155ef4765bb28a6f74ce72050760db85ac3b731222100a03a01f24a749503a80fb958073538b385d68b615c97fe1aabad3462d7fa94beaade0dc2223da157933bfc380d5d4b5fa582c521ee901efa9f8d5dee3eecef5e3f0bf262c4ece1ad4de61159b943fe9ee98283ae68b5009")!
check("bigint mod", AppleIDCrypto.hex((x % m).bytes()) == "5b2b7b04986f8073c3836eea85568d247e8f67d278a5fb5c73a14d1b30025a092a9b5e1667f7da9dd338bdafc5130df269fd58198413028dee25d4cf9444465a47ec43a1b95265396f84eac45a906d783ca776d4eca9a4a38052d355f63ebc9015a653d6c5f8e17373505a7e001295cac4143d714d09714656e20724f15daa604aa864d3d63d5f1ba6b0d5d9b58627382bfc847fbe8170f018c1ae8f62ac8af21ec9ba19ad9b51d0be365fc3851c1f266fe14d49e0a2a9e83a8f99adcf9f31a16a2bf22c1233be3690daaed8d40515ab34b28c949d61d754a98e180c2ceb1db2f086acafeff23c1d36aa9944427dd1c9621e97ea02730ec7c2fac56bd021005b".lowercased().replacingOccurrences(of: "^0+", with: "", options: .regularExpression).padLeftEven())

let salt = Array(0..<16).map { UInt8($0) }
let p = try! GSASRPClient.derivePassword("hunter2", salt: salt, iterations: 1000, protocolName: "s2k")
check("pbkdf2", AppleIDCrypto.hex(p) == "868027379e200960f6bc4768720c987b82e731f0324533f2df9e9f05b25b5e9b")

// Known-answer vectors from the web signer's tests (pysrp, rfc5054 + no_username_in_x, SHA-256, 2048-bit group), s2k and s2k_fo.
// The Swift client must reproduce A, K, M1 and M2 exactly; a wrong H(g) padding fails here instead of on Apple's server.
do {
	let salt = hexBytes("000102030405060708090a0b0c0d0e0f")
	let p = try! GSASRPClient.derivePassword("Correct Horse 9!", salt: salt, iterations: 20000, protocolName: "s2k")
	let c = GSASRPClient(privateKey: hexBytes("60975527035cf2ad1989806f0407210bc81edc04e2762a56afd529ddda2d4393"))
	check("vector s2k A", AppleIDCrypto.hex(c.A) == "4b700f8d48e69c9aae40c684ac7c7c03121e2b7602eb4c3514804ccada0ed4019193a351ecc65a6f854ede91eb096e721b22d701c7adc64e9cedacd75f2e26bb2f5e45dd53dc8dbeafffe82aa49fca0573444691212537a73cf80e25039258205a7edf4749b30adaf25877c62fcd09d6613598bcd4baf2a9727a53706a278148992b2abb23ad5d512d269e16ca11bc0895b5a3b5ec4721cde40a8c39c796e94f0be86dbbeb33da7037018983921aba3f5053195d5ac1da4e567e3c0e75d9e0609f92e850657b2be4771f415b9cacc5c1ecedc30133bf6474f5022c6519d780760ca4d8d3b966b034bd73877c1b3b33f474b9c3c5299a1968f3e6cd3bfe84445a")
	let pr = c.process(username: "Alice.Example@iCloud.com", derivedPassword: p, salt: salt, serverB: hexBytes("2b33e0d19018b4b2be1a1e705894eb07c5a4012bd17a882f5d6f11d88883efad6a12106f7dd059b605fd6a096688af704c9d20449e546877c2fc5a5008988137ae5fb817371691f572430c6d53b417829d7fd38215a3ac9e3208f2aec1bf2b0b4f8bf744a04d0186e65ba32e0e9cf062c0cb3a320d9ade5f40a0da9724e21ceb57317423bd363cd91d43a37bbffb813e2e0373ad1ba798f21bccc8cb41b4f6f0f0536509d315a879fcf117e4f31da79096a61a13970c58c3ea4f4aa30fc14c16cece010cb7bdfc4e99db3a4e7406db758fbf7f0621644a9041774558decbc522042c483b9696cfa6153acf36516a05754a07282be9ce57ef4a079789e6be4587"))!
	check("vector s2k K", AppleIDCrypto.hex(pr.K) == "253ee99079659c5b4580dc5c917172067298bd24db0787bf4e9122ce8539a0e2")
	check("vector s2k M1", AppleIDCrypto.hex(pr.M1) == "e420778cb466fe611d45b43696aab5a1ea231401edbc2d9b9b0dc480fa4cc30f")
	check("vector s2k M2", AppleIDCrypto.hex(pr.expectedM2) == "c66274ab2775a629130b1e65fcb2d76e547ad343793b3fac7a421db1a8392c3c")
}
do {
	let salt = hexBytes("101112131415161718191a1b1c1d1e1f")
	let p = try! GSASRPClient.derivePassword("hunter2 ünï", salt: salt, iterations: 1000, protocolName: "s2k_fo")
	let c = GSASRPClient(privateKey: hexBytes("1f2e3d4c5b6a79881726354453627180918273645546372819aabbccddeeff01"))
	check("vector s2k_fo A", AppleIDCrypto.hex(c.A) == "40891701014062d4874d7c0178e62e3e6cfaf8c7fb7eb22b1b430bdce37ebbf0ba3863925d61f4f378b47bb2cae6e5132858b2f9cb30942c9b2896cc1de550419410707593976f5b3a34110f54ffa06e24c65b8b60d79adbfe96fbd987e1ce1353173d633098d5422356ae0e3bde06ee3b24e28a8742d2708fd77bb76292148f46f184ced461dcbc5131a7d65a68a8962802f79dc4b583cf66edcb031de2b15ba9ef78a0bba4515bc443147ac863e3e6d6a1bbfbb3eb4b5fe841fa5cdd1ccc039a36c60d3847d0de2af255cc0a1542a0e034fab37648a89515a451fedd0d67bb85edfa71257d7f6d2054d97bab560ea4e1a6f8b32a56f94cfe6366541f1f5ed7")
	let pr = c.process(username: "bob@example.com", derivedPassword: p, salt: salt, serverB: hexBytes("7ef840c435a001d703e61b541e85afc6c3eac287a9f07732a6db42a7d07c32cb0198d7b7b08b061595669018ef3d2b158205b4d5f1ec454e46d5f03cebd185a69604bebf5d03824060b22d0880c41019df210061e3964dfdbdd6b44844a778db145a230911709bbd9648515f5b251355dc8163901dff88906019e177cecf480198c1f42f2e4e27bd25e3fdde4f66c10576276c69b142731bb0f194ce1c6b1ddc6e274de7c1db2712761a7373e563daeb2f13a28dbce46cdb119a4a54a47f6caebb14bfcf2047fa24c2e76836e044cd2eeef7889011a89a472bf38599fde93ffe4245b3ca4821f28679a9380caa131f83570e98a25ce43212f58b97c3da40f738"))!
	check("vector s2k_fo K", AppleIDCrypto.hex(pr.K) == "027dfacf8576921dcc7bd4d532a21ea3d3e9b1ef30bdf9f908a4984567c813ed")
	check("vector s2k_fo M1", AppleIDCrypto.hex(pr.M1) == "c4d15c562a268df4991b10ee482de18f470259eb1653c6033d4315153784ea02")
	check("vector s2k_fo M2", AppleIDCrypto.hex(pr.expectedM2) == "41df3f511970e69ac66aa486277731cd93246b136364a53b4510ab9cf73f0379")
}
let key = AppleIDCrypto.randomBytes(32)
let iv = AppleIDCrypto.randomBytes(16)
let sealed = try! AES.GCM.seal(Data("hello".utf8), using: SymmetricKey(data: Data(key)), nonce: AES.GCM.Nonce(data: Data(iv)), authenticating: Data("XYZ".utf8))
let et = Array("XYZ".utf8) + iv + Array(sealed.ciphertext) + Array(sealed.tag)
check("app token gcm (16-byte nonce)", (try? AppleIDCrypto.decryptAppToken(et, sessionKey: key)) == Array("hello".utf8))
print("all self-tests passed")

extension String {
	func padLeftEven() -> String { count % 2 == 1 ? "0" + self : self }
}

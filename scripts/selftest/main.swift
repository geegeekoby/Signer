// CI self-test for Signer's SRP / BigUInt code (built with swiftc on the macOS runner).
import Foundation
import CryptoKit

func hexBytes(_ s: String) -> [UInt8] { BigUInt(hex: s)!.bytes() }
func check(_ name: String, _ ok: Bool) { print((ok ? "PASS " : "FAIL ") + name); if !ok { exit(1) } }

let x = BigUInt(hex: "f246ef76f2b409e6230e23464616f2c141b7f5a1a53c4056c68dc398e6e7119b82c3add8fd7153fc26f72dcd9132916992565ab9b460486d88e6a1939b1a1551517ac67e91b3ef03189fb8461b1884c957789c2970ac246b661155fdffc2d72621c5fea119b31452f8bebe7df52a4231322b40596879cab0e732b5d0a55c4688eec01b985ea850919a278d1f3048cb320beaef3b889d251e722b52c31a8b708bd1fbc3a5da0a6f1c6b2cddcf56d58d017cb7171c4d0a19d9a69303552f85fb89de7d0d5afa8f363df58952a2c97bd5c5b1027c1e68594fedef1fc7bd8b4c181abe55d1b46f877d308bbae39ab8fb5f86da6534e2c650dd3e89614944e004767827aeb2a9441d86d03e0c161aa3d345731cb95b8a15e0198a613c6989200d56117fc754371bdbcc95cf0cb0c5e51195801b4344146207ab9ab2277222172e8ea6c03e3db4c6b1e8545ee2e3ede526f9ab5621afab5d089cc4cdec5b9871564fab7d3f9cff185ea57477ce1e4e553f8985fd1eebfb2d7f6b")!
let m = BigUInt(hex: "5cc490497459b2416d2397d48306c31049eb4c559af2afc509cb34528d27e198668e231298cafcd0dc91fa1dd5526092d679d2f65a6e1ae22e4d371baf25523536903b6cd0e85b35ad43536662f4876ff597d565367eca382f78d105f9272c499b4f4a0662fe744c32e34d31178c679ab4196e45f2392adfd2bc97ac5d5181672e4792bc3fbd69f19e892956b337a2ec59b3155ef4765bb28a6f74ce72050760db85ac3b731222100a03a01f24a749503a80fb958073538b385d68b615c97fe1aabad3462d7fa94beaade0dc2223da157933bfc380d5d4b5fa582c521ee901efa9f8d5dee3eecef5e3f0bf262c4ece1ad4de61159b943fe9ee98283ae68b5009")!
check("bigint mod", AppleIDCrypto.hex((x % m).bytes()) == "5b2b7b04986f8073c3836eea85568d247e8f67d278a5fb5c73a14d1b30025a092a9b5e1667f7da9dd338bdafc5130df269fd58198413028dee25d4cf9444465a47ec43a1b95265396f84eac45a906d783ca776d4eca9a4a38052d355f63ebc9015a653d6c5f8e17373505a7e001295cac4143d714d09714656e20724f15daa604aa864d3d63d5f1ba6b0d5d9b58627382bfc847fbe8170f018c1ae8f62ac8af21ec9ba19ad9b51d0be365fc3851c1f266fe14d49e0a2a9e83a8f99adcf9f31a16a2bf22c1233be3690daaed8d40515ab34b28c949d61d754a98e180c2ceb1db2f086acafeff23c1d36aa9944427dd1c9621e97ea02730ec7c2fac56bd021005b".lowercased().replacingOccurrences(of: "^0+", with: "", options: .regularExpression).padLeftEven())

let salt = Array(0..<16).map { UInt8($0) }
let p = try! GSASRPClient.derivePassword("hunter2", salt: salt, iterations: 1000, protocolName: "s2k")
check("pbkdf2", AppleIDCrypto.hex(p) == "868027379e200960f6bc4768720c987b82e731f0324533f2df9e9f05b25b5e9b")
let client = GSASRPClient(privateKey: Array(1...32).map { UInt8($0) })
let proof = client.process(username: "test@example.com", derivedPassword: p, salt: salt, serverB: hexBytes("853ec6df3c028d48a0672a44e9066943a2f1bf078743de2490c52103903e66d035a8566c2ab953b704bfe2e3d678fde95fa933a0246c74e706b0cfa422c10e0cf20e9fcff068628d9ec05db3cf6cc3fb198a41f3b2474cd561c015b2f9b695ee5dff92bfb2891c869fd07f7b087c4f8d68f7b5f4ec7a2a86ad95720a0ca0d66ff6794b21fb0a1a0aba34c30e51d1640483b25917fd567c206623c79e765158277bdd0d8a6df8e44fcb99be2841feecd6e5314503262510005f5b50df1c3603543e690e48b18e4fcd1842b3e3acb2f33cb3098e9759b16a722fd06b1f3f7404912072ad759f0cd53ce4ef7a5fc3aac61a7e18554bc5aa27cf2fac00b0941de343"))!
check("srp M1", AppleIDCrypto.hex(proof.M1) == "6ef081a7336d50c3650337d87a6e9d780fca535514764f836bf91047342c82e5")
check("srp M2", AppleIDCrypto.hex(proof.expectedM2) == "33d5c80a89bb0bc88e65c9c2526b6b9e2308aaa0420b884c0fbb3c6c543d98ad")
let key = AppleIDCrypto.randomBytes(32)
let iv = AppleIDCrypto.randomBytes(16)
let sealed = try! AES.GCM.seal(Data("hello".utf8), using: SymmetricKey(data: Data(key)), nonce: AES.GCM.Nonce(data: Data(iv)), authenticating: Data("XYZ".utf8))
let et = Array("XYZ".utf8) + iv + Array(sealed.ciphertext) + Array(sealed.tag)
check("app token gcm (16-byte nonce)", (try? AppleIDCrypto.decryptAppToken(et, sessionKey: key)) == Array("hello".utf8))
print("all self-tests passed")

extension String {
	func padLeftEven() -> String { count % 2 == 1 ? "0" + self : self }
}

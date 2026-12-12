//
//  LoopbackVPN.swift
//  IDeviceKit extension for Assign (MIT).
//
//  A free Apple ID can't carry the Network Extension entitlement, so Assign can't run its own
//  VPN. It relies on a loopback VPN app that routes 10.7.0.1 back to this iPhone: the official
//  WireGuard app with Assign's tunnel (answered by WireGuardResponder inside Assign), or
//  LocalDevVPN / StosVPN. This checks for it.
//

import Foundation
import IDevice

public struct LoopbackVPNStatus: Equatable {
	/// A tunnel interface with a 10.7.0.x address exists.
	public var tunnelInterfaceUp: Bool
	/// lockdownd answered on 10.7.0.1:62078 through the tunnel.
	public var lockdownReachable: Bool
	/// Name of the interface we saw (for example utun4).
	public var interfaceName: String?

	public init(tunnelInterfaceUp: Bool, lockdownReachable: Bool, interfaceName: String?) {
		self.tunnelInterfaceUp = tunnelInterfaceUp
		self.lockdownReachable = lockdownReachable
		self.interfaceName = interfaceName
	}

	public var isReady: Bool { lockdownReachable || (tunnelInterfaceUp && HeartbeatManager.shared.isRsd) }
}

public enum LoopbackVPN {
	public static func check() -> LoopbackVPNStatus {
		var name: String?
		var ifaddr: UnsafeMutablePointer<ifaddrs>?
		if getifaddrs(&ifaddr) == 0, let first = ifaddr {
			var ptr: UnsafeMutablePointer<ifaddrs>? = first
			while let cur = ptr {
				if let sa = cur.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
					var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
					if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
						let ip = String(cString: host)
						let ifname = String(cString: cur.pointee.ifa_name)
						if ip.hasPrefix("10.7.0.") && (ifname.hasPrefix("utun") || ifname.hasPrefix("ipsec")) {
							name = ifname
						}
					}
				}
				ptr = cur.pointee.ifa_next
			}
			freeifaddrs(ifaddr)
		}
		let reachable = HeartbeatManager.shared.checkSocketConnection(port: UInt16(LOCKDOWN_PORT), timeoutInSeconds: 1.0).isConnected
		return LoopbackVPNStatus(tunnelInterfaceUp: name != nil, lockdownReachable: reachable, interfaceName: name)
	}
}

/// Finds ports advertised as _remotepairing._tcp on the local network. Only the port matters:
/// Assign always connects to 10.7.0.1, which the loopback VPN routes to this iPhone.
public final class RemotePairingPortFinder: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
	private let _browser = NetServiceBrowser()
	private var _services: [NetService] = []
	private var _ports: Set<UInt16> = []

	@MainActor
	public static func find(timeout: TimeInterval = 2.5) async -> [UInt16] {
		let finder = RemotePairingPortFinder()
		finder._browser.delegate = finder
		finder._browser.searchForServices(ofType: "_remotepairing._tcp.", inDomain: "local.")
		try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
		finder._browser.stop()
		finder._services.forEach { $0.stop() }
		return Array(finder._ports).sorted()
	}

	public func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
		_services.append(service)
		service.delegate = self
		service.resolve(withTimeout: 2)
	}

	public func netServiceDidResolveAddress(_ sender: NetService) {
		if sender.port > 0 { _ports.insert(UInt16(sender.port)) }
	}
}

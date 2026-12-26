import Foundation
@main struct Check {
 static func main() {
  for (line,expectReconnect,expectReady) in [("GET /ready HTTP/1.1",false,true),("POST /reconnect HTTP/1.0",true,false),("GET /ready?source=shortcut HTTP/1.1",false,true),("GET /ready-extra HTTP/1.1",false,false),("POST /reconnectivity HTTP/1.1",false,false),("GET /ready/path HTTP/1.1",false,false),("HEAD /ready HTTP/1.1",false,false)] {
   let (a,b)=routeFlags(line);precondition(a==expectReconnect && b==expectReady,"Wrong route for \(line)")
  }
  let request=Data("GET /ready HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8)
  func expectReply(_ connection: NWConnection, _ expected: String, _ message: String) {
   var replies: [String] = []
   readRequest(from: connection) { replies.append($0) }
   precondition(replies == [expected], message)
  }
  for split in 1..<request.count {
   let connection=NWConnection([Data(request.prefix(split)),Data(request.dropFirst(split))])
   expectReply(connection, "GET /ready HTTP/1.1", "Fragmented request must complete once at byte \(split)")
  }
  expectReply(NWConnection(request.map { Data([$0]) }), "GET /ready HTTP/1.1", "Byte-wise read must complete once")
  expectReply(NWConnection([Data(repeating: 65, count: 4096)]), "", "Oversized request must fail once")
  expectReply(NWConnection([Data("GET /ready".utf8)]), "", "Disconnect must fail once")
  let broken=NWConnection([Data("GET /".utf8),Data("ready HTTP/1.1\r\n".utf8)])
  broken.failure=NSError(domain:"fixture",code:1)
  expectReply(broken, "", "Receive error must fail once")
  print("PASS: history-reconnect-route")
 }
}

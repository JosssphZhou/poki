import Foundation
@main struct Check {
 static func main() {
  for (line,expectReconnect,expectReady) in [("GET /ready HTTP/1.1",false,true),("POST /reconnect HTTP/1.0",true,false),("GET /ready?source=shortcut HTTP/1.1",false,true),("GET /ready-extra HTTP/1.1",false,false),("POST /reconnectivity HTTP/1.1",false,false),("GET /ready/path HTTP/1.1",false,false),("HEAD /ready HTTP/1.1",false,false)] {
   let (a,b)=routeFlags(line);precondition(a==expectReconnect && b==expectReady,"Wrong route for \(line)")
  }
  print("PASS: history-reconnect-route")
 }
}

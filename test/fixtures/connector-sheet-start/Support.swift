import Foundation
typealias ASPresentationAnchor = NSObject
protocol ASWebAuthenticationPresentationContextProviding:AnyObject {func presentationAnchor(for session:ASWebAuthenticationSession)->ASPresentationAnchor}
struct ASWebAuthenticationSessionError:Error { enum Code {case canceledLogin}; let code:Code }
enum MCPConnectorError:Error {case cancelled}
class UIWindowScene:NSObject {var keyWindow:ASPresentationAnchor? {nil}}
class UIApplication {static let shared = UIApplication(); var connectedScenes:[NSObject] {[]}}
final class ASWebAuthenticationSession {
 enum Callback {case customScheme(String)}
 weak var presentationContextProvider:(any ASWebAuthenticationPresentationContextProviding)?
 var prefersEphemeralWebBrowserSession = false
 let completion:(URL?,Error?)->Void
 init(url:URL,callback:Callback,completionHandler:@escaping(URL?,Error?)->Void){completion=completionHandler}
 func start()->Bool {false}
 func cancel(){completion(nil,MCPConnectorError.cancelled)}
}

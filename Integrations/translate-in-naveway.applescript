use framework "Foundation"
use framework "AppKit"
use scripting additions

on run arguments
    if (count of arguments) is not 1 then error "Pass one text argument."
    set original to current application's NSString's stringWithString:(item 1 of arguments)
    set whitespace to current application's NSCharacterSet's whitespaceAndNewlineCharacterSet()
    if ((original's stringByTrimmingCharactersInSet:whitespace) as text) is "" then error "Enter text to translate."
    if (original's lengthOfBytesUsingEncoding:(current application's NSUTF8StringEncoding)) > 16384 then error "The input exceeds the Naveway translation limit."

    set components to current application's NSURLComponents's componentsWithString:"naveway://translate"
    set queryItem to current application's NSURLQueryItem's queryItemWithName:"text" value:original
    components's setQueryItems:{queryItem}
    set workspace to current application's NSWorkspace's sharedWorkspace()
    set didOpen to workspace's openURL:(components's |URL|())
    if didOpen is false then error "Install and open Naveway to register its translation action."
end run

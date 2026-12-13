import Foundation

nonisolated extension AgentPresenceOSC {
  public static let planToolName = "ExitPlanMode"
  public static let questionToolName = "AskUserQuestion"
  public static let unannouncedTools = [planToolName, questionToolName]

  static let toolNameByteBudget = 128
  static let toolUseIDByteBudget = 64
  static let toolDetailByteBudget = 160
  static let toolDetailScanBytes = 4_096
  static let toolPayloadHeadBytes = 8_192
  static let toolPayloadTailBytes = 512

  // Claude Code writes the hook's own "tool_use_id" last, after a tool result that can nest others and be megabytes.
  static let toolFieldsAwk =
    #"function ws(c){return c==" "||c=="\t"||c=="\n"||c=="\r"}"#
    + #"function sv(s,key,cap,last,  p,i,v,o,c,e){p="\"" key "\"";v="";while((i=index(s,p))>0){"#
    + #"s=substr(s,i+length(p));i=1;while(ws(substr(s,i,1)))i++;if(substr(s,i,1)!=":")continue;i++;"#
    + #"while(ws(substr(s,i,1)))i++;if(substr(s,i,1)!="\"")continue;i++;o="";e=0;"#
    + #"while(length(o)<cap){c=substr(s,i,1);if(c=="")break;if(e){o=o c;e=0}else if(c=="\\"){o=o c;e=1}"#
    + #"else if(c=="\"")break;else o=o c;i++}v=o;if(!last)break}return v}"#
    + #"function tok(v,cap){if(length(v)>cap||v!~/^[A-Za-z0-9_.-]+$/)return "";return v}"#
    + #"NR==1&&/}$/{d=$0;exit}{d=d $0}"#
    + #"END{n=length(d);h=substr(d,1,head);t=substr(d,n>tail?n-tail+1:1);"#
    + #"id=sv(t,"tool_use_id",idcap+1,1);if(id=="")id=sv(h,"tool_use_id",idcap+1,1);"#
    + #"b=h;k=index(b,"\"tool_input\"");if(k>0)b=substr(b,1,k-1);ag=tok(sv(b,"agent_id",idcap+1,0),idcap);"#
    + #"v="";m=split(keys,ks,",");for(j=1;j<=m;j++){v=sv(d,ks[j],scan,0);if(v=="")continue;"#
    + #"if(leafonly&&ks[j]~/path$/){q=split(v,ps,"/");v=ps[q]}break}"#
    + #"printf "%s|%s|%s|%s",tok(sv(h,"tool_name",namecap+1,0),namecap),tok(id,idcap),ag,substr(v,1,budget)}"#

  private static func toolFieldsShell() -> String {
    #"LC_ALL=C awk -v keys="" -v budget=\#(toolDetailByteBudget) -v leafonly=1 "#
      + #"-v scan=\#(toolDetailScanBytes) -v head=\#(toolPayloadHeadBytes) -v tail=\#(toolPayloadTailBytes) "#
      + #"-v namecap=\#(toolNameByteBudget) -v idcap=\#(toolUseIDByteBudget) '\#(toolFieldsAwk)'"#
  }

  private static let splitToolFieldsSnippet =
    #"__tn=${__to%%|*}; __to=${__to#*|}; __ti=${__to%%|*}; __to=${__to#*|}; __ta=${__to%%|*}; __td=${__to#*|}"#

  static let toolFieldsFromCapturedInputSnippet =
    #"__to=$(printf '%s' "$__in" | \#(toolFieldsShell())); \#(splitToolFieldsSnippet)"#
}

import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessLiveStateTests` 用のゲート付き Python ACP スタブとスクリプト子セッション起動ヘルパー。
extension HarnessLiveStateTests {
  func openHubWithScriptedChild(
    registry: HarnessHubRegistry,
    childScript: String
  ) throws -> HarnessHub {
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: HarnessRoleIdentity(name: "scripted", source: .user),
        prompt: "work", allowedSkills: [], allowedRoles: []))
    Support.assignRoles(registry, ["scripted": Support.fake(.codex)])
    return try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .claude,
          launcher: { kind in
            if kind == .claude {
              return HarnessAdapterCommand(
                executable: HarnessTestSupport.fakeACPPath,
                arguments: ["--cli-style", "claude"],
                environment: ["PATH": "/usr/bin:/bin"])
            }
            return HarnessAdapterCommand(
              executable: childScript, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          },
          contextProvider: provider))
    }
  }

  func makeLiveProgressScript(
    named name: String,
    gate1Path: String,
    gate2Path: String
  ) throws -> String {
    let header = pythonACPPreamble(agentName: "live-py", defaultSid: "live-s1")
    let branches = liveProgressPromptBranchLines(gate1Path: gate1Path, gate2Path: gate2Path)
    let footer = ["    send({'jsonrpc':'2.0','id':mid,'result':{'stopReason':'end_turn'}})"]
    return try HarnessTestSupport.makePythonScript(
      named: name, body: (header + branches + footer).joined(separator: "\n"))
  }

  func makeChildToolGateScript(
    named name: String,
    gateOut: String,
    gateTool2: String,
    gateDone: String
  ) throws -> String {
    let outLit = HarnessEngineTests.jsonLiteral(gateOut)
    let tool2Lit = HarnessEngineTests.jsonLiteral(gateTool2)
    let doneLit = HarnessEngineTests.jsonLiteral(gateDone)
    let header = pythonACPPreamble(agentName: "s-py", defaultSid: "cs1")
    let body: [String] = [
      "    u1 = {'sessionUpdate':'tool_call','toolCallId':'t1','title':'swift build',",
      "          'kind':'execute','status':'in_progress'}",
      "    upd(sid, u1)",
      "    while not os.path.exists(\(outLit)): time.sleep(0.01)",
      "    for out in ('chunk-1\\n', 'chunk-2\\n'):",
      "      delta = {'terminal_output_delta':{'data':out}}",
      "      upd(sid, {'sessionUpdate':'tool_call_update','toolCallId':'t1','_meta':delta})",
      "    while not os.path.exists(\(tool2Lit)): time.sleep(0.01)",
      "    u2 = {'sessionUpdate':'tool_call','toolCallId':'t2','title':'README.md',",
      "          'kind':'read','status':'in_progress'}",
      "    upd(sid, u2)",
      "    while not os.path.exists(\(doneLit)): time.sleep(0.01)",
      "    upd(sid, {'sessionUpdate':'tool_call_update','toolCallId':'t2','status':'completed'})",
      "    upd(sid, {'sessionUpdate':'tool_call_update','toolCallId':'t1','status':'completed'})",
      "    upd(sid, {'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':'child-ok'}})",
      "    send({'jsonrpc':'2.0','id':mid,'result':{'stopReason':'end_turn'}})",
    ]
    return try HarnessTestSupport.makePythonScript(
      named: name, body: (header + body).joined(separator: "\n"))
  }

  func makeRootThoughtGateScript(
    named name: String,
    gateLine1: String,
    gateLine2: String,
    gateDone: String
  ) throws -> String {
    let l1 = HarnessEngineTests.jsonLiteral(gateLine1)
    let l2 = HarnessEngineTests.jsonLiteral(gateLine2)
    let done = HarnessEngineTests.jsonLiteral(gateDone)
    let header = pythonACPPreamble(agentName: "t-py", defaultSid: "ts1")
    let body: [String] = [
      "    upd(sid, {'sessionUpdate':'agent_thought_chunk','content':{'type':'text','text':'設計を'}})",
      "    while not os.path.exists(\(l1)): time.sleep(0.01)",
      "    upd(sid, {'sessionUpdate':'agent_thought_chunk','content':{'type':'text','text':'確認'}})",
      "    while not os.path.exists(\(l2)): time.sleep(0.01)",
      "    upd(sid, {'sessionUpdate':'agent_thought_chunk','content':{'type':'text','text':'\\n2行目の思考'}})",
      "    while not os.path.exists(\(done)): time.sleep(0.01)",
      "    upd(sid, {'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':'ok'}})",
      "    send({'jsonrpc':'2.0','id':mid,'result':{'stopReason':'end_turn'}})",
    ]
    return try HarnessTestSupport.makePythonScript(
      named: name, body: (header + body).joined(separator: "\n"))
  }

  private func pythonACPPreamble(agentName: String, defaultSid: String) -> [String] {
    [
      "import json, os, sys, time",
      HarnessTestSupport.signalSafeStdinReader,
      "def send(obj): print(json.dumps(obj), flush=True)",
      "def upd(sid, u): send({'jsonrpc':'2.0','method':'session/update','params':{'sessionId':sid,'update':u}})",
      "caps = {'sessionCapabilities':{'resume':{},'systemPrompt':{}}}",
      "init_res = {'protocolVersion':1,'agentInfo':{'name':'\(agentName)','version':'1'},'agentCapabilities':caps}",
      "mo = \(HarnessTestSupport.defaultModeConfigOptionPython)",
      "md = {'id':'model','name':'Model','category':'model','type':'select','currentValue':'fake-small',",
      "      'options':[{'value':'fake-small','name':'fake-small'}]}",
      "opts = {'mode': mo, 'model': md}",
      "for line in iter_stdin_lines():",
      "  msg = json.loads(line)",
      "  m, mid = msg.get('method'), msg.get('id')",
      "  if m == 'initialize': send({'jsonrpc':'2.0','id':mid,'result':init_res})",
      "  elif m in ('session/new','session/resume'):",
      "    sid = msg.get('params',{}).get('sessionId','\(defaultSid)')",
      "    send({'jsonrpc':'2.0','id':mid,'result':{'sessionId':sid,'configOptions':[mo, md]}})",
      "  elif m == 'session/set_config_option':",
      "    opts[msg['params']['configId']]['currentValue'] = msg['params']['value']",
      "    send({'jsonrpc':'2.0','id':mid,'result':{'configOptions':[mo, md]}})",
      "  elif m == 'session/prompt':",
      "    sid = msg['params']['sessionId']",
      "    txt = ''.join(b.get('text','') for b in msg['params'].get('prompt',[]))",
    ]
  }

  private func liveProgressPromptBranchLines(gate1Path: String, gate2Path: String) -> [String] {
    let gate1Lit = HarnessEngineTests.jsonLiteral(gate1Path)
    let gate2Lit = HarnessEngineTests.jsonLiteral(gate2Path)
    return [
      "    if 'GATE_PHASES' in txt:",
      "      upd(sid, {'sessionUpdate':'agent_thought_chunk','content':{'type':'text','text':'方針を考える'}})",
      "      tc = {'toolCallId':'tc-p','title':'gate-perm','kind':'execute'}",
      "      opt = [{'optionId':'allow','name':'Allow','kind':'allow_once'}]",
      "      send({'jsonrpc':'2.0','id':'p1','method':'session/request_permission',",
      "            'params':{'sessionId':sid,'toolCall':tc,'options':opt}})",
      "      for r in iter_stdin_lines():",
      "        if json.loads(r).get('id') == 'p1': break",
      "      u_r = {'sessionUpdate':'tool_call','toolCallId':'tc-r','title':'README.md',",
      "             'kind':'read','status':'in_progress'}",
      "      upd(sid, u_r)",
      "      while not os.path.exists(\(gate1Lit)): time.sleep(0.01)",
      "      upd(sid, {'sessionUpdate':'tool_call_update','toolCallId':'tc-r','status':'completed'})",
      "      upd(sid, {'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':'done1'}})",
      "    elif 'GATE_SECOND' in txt:",
      "      u_s = {'sessionUpdate':'tool_call','toolCallId':'tc-s','title':'second-turn',",
      "             'kind':'execute','status':'in_progress'}",
      "      upd(sid, u_s)",
      "      while not os.path.exists(\(gate2Lit)): time.sleep(0.01)",
      "      upd(sid, {'sessionUpdate':'tool_call_update','toolCallId':'tc-s','status':'completed'})",
      "      upd(sid, {'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':'done2'}})",
      "    elif 'MULTI_CHUNK' in txt:",
      "      for chunk in ('思考1', '思考2', '思考3'):",
      "        upd(sid, {'sessionUpdate':'agent_thought_chunk','content':{'type':'text','text':chunk}})",
      "      u_b = {'sessionUpdate':'tool_call','toolCallId':'tc-b','title':'cargo test',",
      "             'kind':'execute','status':'in_progress'}",
      "      upd(sid, u_b)",
      "      for out in ('line1\\n', 'line2\\n', 'line3\\n'):",
      "        delta = {'terminal_output_delta':{'data':out}}",
      "        upd(sid, {'sessionUpdate':'tool_call_update','toolCallId':'tc-b','_meta':delta})",
      "      u_c = {'sessionUpdate':'tool_call','toolCallId':'tc-c','title':'README.md',",
      "             'kind':'read','status':'in_progress'}",
      "      upd(sid, u_c)",
      "      upd(sid, {'sessionUpdate':'tool_call_update','toolCallId':'tc-c','status':'completed'})",
      "      upd(sid, {'sessionUpdate':'tool_call_update','toolCallId':'tc-b','status':'completed'})",
      "      for chunk in ('回答1', '回答2', '回答3'):",
      "        upd(sid, {'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':chunk}})",
      "    else:",
      "      upd(sid, {'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':'ok'}})",
    ]
  }
}

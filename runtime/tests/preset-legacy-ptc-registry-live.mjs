// Real patched rc2 Host: exact legacy PTC executor upgrades in memory; unknown shapes stay invalid.
// DSH_PREFIX=<fully patched rc2 prefix> DSH_EVIDENCE_DIR=<new dir> node runtime/tests/preset-legacy-ptc-registry-live.mjs
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { createHash } from 'node:crypto';
import { createServer } from 'node:http';
import * as fs from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
const prefix = resolve(process.env.DSH_PREFIX ?? '');
const repo = fileURLToPath(new URL('../../', import.meta.url));
const root = await fs.mkdtemp(join(tmpdir(), 'dsh-legacy-ptc-'));
const home = join(root, 'home'), workspace = join(root, 'workspace');
await fs.mkdir(home); await fs.mkdir(workspace);
const evidence = process.env.DSH_EVIDENCE_DIR ? resolve(process.env.DSH_EVIDENCE_DIR) : join(root, 'evidence');
await fs.mkdir(evidence, {recursive:true});
const redact = s => s.replace(/token=[A-Za-z0-9._~%-]+/g, 'token=<redacted>');
const sha = b => createHash('sha256').update(b).digest('hex');
const presetModule = join(prefix, 'node_modules/@deepseek-ai/dsh-agent-preset/lib/index.js');
assert.equal(sha(await fs.readFile(presetModule)), '33937dcdda55152d200a9efc072fdae3bc3224352219346711a4812d278820e3', 'canonical patched preset module');
const fixturePath = join(repo, 'runtime/tests/fixtures/preset-ptc-creator-legacy.yml');
const fixtureBytes = await fs.readFile(fixturePath);
const captured = fixtureBytes.toString('utf8').replaceAll('\r\n', '\n');
const oldRow = "- id: tool-executor-ptc\n  name: '@deepseek-ai/dsh-tool-executor-ptc'\n";
assert.equal(captured.split(oldRow).length - 1, 1);
const sentinel = '    prefix: You are a coding agent powered by the {{model}} model.';
assert.equal(captured.split(sentinel).length - 1, 1);
const synthetic = captured.replace(sentinel, sentinel + ' W17_CUSTOM_PERSONA_SENTINEL');
const wrapper = (id, plugins) => ['- insert:', '    - id: preset-' + id, "      name: '@deepseek-ai/dsh-agent-preset'", '      config:', '        id: ' + id, ...(id === 'ptc-creator' ? ["        name: 'PTC 创造模式'"] : []), '        plugins:', ...plugins.filter(line => line !== '').map(line => '          ' + line), ''].join('\n');
const fixture = { 'ptc-creator': synthetic };
for (const [label, replacement] of Object.entries({
  'disabled-row': oldRow.replace('- id:', '- disabled: true\n  id:'),
  'config-row': oldRow + '  config: {}\n',
  'wrong-package': oldRow.replace('dsh-tool-executor-ptc', 'dsh-tool-executor-native'),
  'duplicate-row': oldRow + oldRow,
  'unknown-field': oldRow + '  extra: retained\n',
  'already-registry': "- id: tool-registry-ptc\n  name: '@deepseek-ai/dsh-tool-registry-ptc'\n" + oldRow,
  'registry-by-name': "- id: synthetic-current\n  name: '@deepseek-ai/dsh-tool-registry-ptc'\n" + oldRow,
})) fixture[label] = synthetic.replace(oldRow, replacement);
const patches = []; const inputHashes = {};
for (const [id, text] of Object.entries(fixture)) {
  const path = join(root, id + '.patch.yml'); await fs.writeFile(path, wrapper(id, text.split('\n'))); inputHashes[id] = sha(await fs.readFile(path)); patches.push('--patch', path);
}
for (const name of ['standard', 'ptc']) patches.push('--patch', join(prefix, 'node_modules/@deepseek-ai/dsh-web-app/presets', name + '.patch.yml'));
let modelRequests = 0;
const model = createServer((_req, res) => { modelRequests++; res.statusCode = 500; res.end('Unexpected model request'); });
model.listen(0, '127.0.0.1'); await once(model, 'listening');
const patch = ['session-title-llm','llm-pi-ai','llm-deepseek-account','session-telemetry-otel','desktop-product-telemetry','web-search-deepseek','web-deepseek-api','web-fetch-http','tool-web'].map(id => ({id, disabled:true}));
patch.push({id:'llm-deepseek',config:{baseURL:`http://127.0.0.1:${model.address().port}/v1`,apiKeyEnv:'OWN_UNUSED_KEY'}},{id:'agent-default-model',config:{provider:'deepseek-official',model:'deepseek-flash'}},{id:'session-persistence-jsonl',config:{root:join(home,'sessions'),compression:'none'}},{id:'sandbox-policy',config:{mode:'danger-full-access',workspaceRoot:workspace}},{id:'permission',config:{defaultPreset:'danger-full-access'}},{id:'fs-sandbox',config:{cwd:workspace}},{insert:[{id:'preset-scope-observer',name:join(repo,'runtime/tests/fixtures/preset-scope-observer.mjs')}]});
const patchPath = join(root, 'host.patch.json'); await fs.writeFile(patchPath, JSON.stringify(patch));
const env = { ...Object.fromEntries(['PATH','LANG','LC_ALL','TMPDIR'].filter(k=>process.env[k]).map(k=>[k,process.env[k]])), HOME:home, DSH_HOME:home, DSH_TELEMETRY_DISABLED:'1', OWN_UNUSED_KEY:'synthetic-unused' };
const child = spawn(process.execPath, [join(prefix, 'node_modules/@deepseek-ai/dsh/lib/bin.js'), 'web', ...patches, '--patch', patchPath, '--host', '127.0.0.1', '--port', '0', '--no-open'], {cwd:workspace,env,stdio:['ignore','pipe','pipe']});
const closed = once(child, 'close'); let hostLog = ''; let origin, token;
const ready = new Promise((resolveReady,reject) => {
  const timeout = setTimeout(()=>reject(Error('Host did not become ready')),45000);
  const consume = b => { hostLog += b.toString(); const m = hostLog.match(/dsh web: (http:\/\/127\.0\.0\.1:\d+)\/\?token=([\w-]+)/); if(m){origin=m[1];token=m[2];clearTimeout(timeout);resolveReady();} };
  child.stdout.on('data',consume); child.stderr.on('data',consume); child.once('error',reject); closed.then(()=>{clearTimeout(timeout);reject(Error('Host exited before ready'));});
});
let audit = [];
try {
  await ready;
  const login = await fetch(`${origin}/?token=${token}`, {redirect:'manual',signal:AbortSignal.timeout(10000)});
  assert.equal(login.status,303); const cookie = login.headers.getSetCookie().map(x=>x.split(';')[0]).join('; '); assert(cookie);
  let seq = 0;
  async function rpc(method,args={},allowError=false){
    const response = await fetch(`${origin}/api/${method}`,{method:'POST',headers:{cookie,'content-type':'application/json'},body:JSON.stringify({type:'client-request',rpcId:`proof-${++seq}`,method,payload:{args}}),signal:AbortSignal.timeout(30000)});
    assert.equal(response.status,200,method); const envelope = await response.json(); assert.equal(envelope.type,'server-response',method); const result=envelope.result;
    audit.push({method,ok:result?.ok,error:result?.error?.code}); if(!result?.ok && !allowError) throw Error(method+': '+JSON.stringify(result)); return allowError?result:result.value;
  }
  const roster = await rpc('agentPresets/list');
  const custom = roster.presets.find(p=>p.id==='ptc-creator');
  assert(custom && custom.name==='PTC 创造模式' && !custom.broken, JSON.stringify(custom));
  assert(roster.presets.some(p=>p.id==='standard' && !p.broken), 'stock standard healthy');
  assert(roster.presets.some(p=>p.id==='ptc' && !p.broken), 'stock PTC healthy');
  const settings = await rpc('settings/describe'); const section = settings.namespaces.find(n=>n.ns==='agent-preset-registry'); assert(section && section.revision !== undefined, JSON.stringify(settings));
  await rpc('settings/update',{ns:'agent-preset-registry',patch:{selectedDefault:'ptc-creator'},expectedRevision:section.revision});
  const selected = (await rpc('agentPresets/list')).presets.find(p=>p.id==='ptc-creator'); assert(selected?.isDefault && !selected.broken, JSON.stringify(selected));
  const read = await rpc('agentPresets/read',{agentPreset:'ptc-creator'});
  assert(read.content.includes('tool-registry-ptc') && read.content.includes('@deepseek-ai/dsh-tool-registry-ptc'), read.content);
  assert(!read.content.includes('tool-executor-ptc') && read.content.includes('workflow-ptc') && read.content.includes('modelSelection: true') && read.content.includes('W17_CUSTOM_PERSONA_SENTINEL'), read.content);
  const rejected = [];
  const disabledRead = await rpc('agentPresets/read',{agentPreset:'disabled-row'});
  assert(disabledRead.content.includes('tool-executor-ptc') && disabledRead.content.includes('disabled: true') && !disabledRead.content.includes('tool-registry-ptc'), 'disabled row must stay disabled, not be enabled');
  assert(!roster.presets.find(p=>p.id==='disabled-row').broken, 'disabled row needs no executor');
  for (const id of ['config-row','wrong-package','duplicate-row','unknown-field','already-registry','registry-by-name']) {
    const listed = roster.presets.find(p=>p.id===id); assert(listed?.broken, id+' remains visibly broken');
    const failed = await rpc('session/create',{request:{agentPreset:id,cwd:workspace}},true);
    assert(!failed.ok && failed.error.code==='agent-preset/invalid', JSON.stringify(failed));
    rejected.push({variant:id,code:failed.error.code,diagnostic:failed.error.message});
  }
  const proofs = [];
  for (const [preset, requested, mode] of [['ptc-creator',undefined,'workflow'],['ptc-creator','ptc-creator','ptc'],['standard','standard',null],['ptc','ptc','ptc']]) {
    const created = await rpc('session/create',{request:{...(requested===undefined?{}:{agentPreset:requested}),cwd:workspace}});
    assert(created.sessionId && created.agentPreset===preset, JSON.stringify(created));
    const response = await fetch(`${origin}/preset-scope-proof?id=${created.sessionId}${mode===null?'':'&code='+mode}`,{headers:{cookie},signal:AbortSignal.timeout(45000)});
    const raw = await response.text(); if(response.status!==200) throw Error('scope observer '+response.status+' '+raw.slice(0,3000)); const proof = JSON.parse(raw);
    assert.equal(proof.preset,preset);
    if (mode === null) assert.equal(proof.root,'NativeToolRegistry');
    else {
      assert.equal(proof.root,'PtcToolRegistry');
      assert(proof.tools.includes('run_code'));
      const call = proof.results?.[0]; assert(call && call.isError===false, JSON.stringify(proof));
      const output = call.value?.logs?.join('') ?? '';
      if (preset === 'ptc-creator') {
        assert.equal(proof.workflowEngine,'PtcWorkflowEngine');
        if (mode === 'ptc') assert(output.includes('W17_PTC_OK'), output);
        if (mode === 'workflow') assert(output.includes('"ok":true') || output.includes('"ok": true'), output);
      }
    }
    proofs.push({preset,defaultCreated:requested===undefined,mode,root:proof.root,workflowEngine:proof.workflowEngine,tools:proof.tools,results:proof.results});
  }
  for (const [id,text] of Object.entries(fixture)) assert.equal(sha(await fs.readFile(join(root,id+'.patch.yml'))), inputHashes[id], 'input changed: '+id);
  assert.equal(sha(await fs.readFile(fixturePath)), sha(fixtureBytes));
  assert.equal(modelRequests,0);
  assert(!hostLog.includes('did not activate'), 'inactive required Host entry');
  const result = {status:'PASS_REAL_RC2_LEGACY_PTC_REGISTRY',version:'0.3.0-rc.2',proofs,rejected,disabledRowNotEnabled:true,originalProfileBytesUnchanged:true,modelRequests,scope:'actual captured custom preset with synthetic persona marker; real patched Host activation, default session/create, scoped PTC run_code and workflow execution without model calls; stock standard/PTC positive controls; disabled row stays disabled; six non-exact enabled variants remain invalid; no Android or model generation'};
  await fs.writeFile(join(evidence,'result.json'),JSON.stringify(result,null,2)); console.log(JSON.stringify(result));
} catch (error) {
  await fs.writeFile(join(evidence,'host.log'),redact(hostLog));
  await fs.writeFile(join(evidence,'audit.json'),JSON.stringify(audit,null,2));
  console.error(redact(error.stack ?? String(error))); if(process.env.DSH_DEBUG_LOG) console.error(redact(hostLog).slice(-7000)); process.exitCode=1;
} finally {
  child.kill('SIGTERM'); await Promise.race([closed,new Promise(r=>setTimeout(r,5000))]); model.closeAllConnections(); await new Promise(r=>model.close(r)); await fs.rm(root,{recursive:true,force:true});
}

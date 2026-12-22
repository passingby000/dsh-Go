// Authenticated observation of the actual preset-scoped runtime; no model requests.
export const name = 'preset-scope-observer';
export const inject = ['agents', 'tools', 'agentPresets', 'webServer'];
export function apply(ctx) {
  // Host webserver enforces its normal owner-cookie policy for this route.
  ctx.effect(() => ctx.webServer.register({ kind: 'exact', path: '/preset-scope-proof', auth: 'required', handler: async (req, res) => {
    try {
      const url = new URL(req.url, 'http://127.0.0.1');
      const agent = ctx.agents.get(url.searchParams.get('id'));
      if (agent === undefined) throw Error('live agent not found');
      const root = ctx.tools.selectRoot(agent);
      const engine = ctx.agentPresets.serviceFor(agent, 'workflowEngine');
      const proof = { preset: ctx.agentPresets.composedPreset(agent.ctx), root: root?.constructor?.name, workflowEngine: engine?.constructor?.name, tools: ctx.tools.getAll(agent).map(x => x.name) };
      const code = url.searchParams.get('code');
      if (code !== null) {
        const program = code === 'ptc' ? "console.log('W17_PTC_OK')" : "const r = await tools.workflow({ meta: { name: 'synthetic-scope-check', description: 'Verify workflow engine coexists with PTC registry' }, script: 'return { ok: true };' }); console.log(JSON.stringify(r));";
        const batch = await ctx.tools.execute({ agent, signal: AbortSignal.timeout(30000), calls: [{ id: 'scope-proof-' + code, name: 'run_code', arguments: JSON.stringify({ code: program, description: 'Verify scoped runtime without a model' }) }] });
        proof.results = batch.results.map(entry => ({ isError: entry.result?.isError, value: entry.result?.value }));
      }
      res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify(proof));
    } catch (error) { res.writeHead(500, { 'content-type': 'application/json' }); res.end(JSON.stringify({ error: String(error?.stack ?? error) })); }
  } }));
}

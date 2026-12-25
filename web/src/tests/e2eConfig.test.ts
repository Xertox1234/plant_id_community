/** The settings that let the end-to-end tests run beside other servers. */
import { execFileSync } from 'node:child_process';
import { afterEach, describe, expect, it, vi } from 'vitest';

/** `e2e/config.js` as it is with these variables set; empty is as good as unset. */
async function load(env: { web?: string; api?: string; venv?: string } = {}) {
  vi.resetModules();
  vi.stubEnv('E2E_WEB_PORT', env.web ?? '');
  vi.stubEnv('E2E_API_PORT', env.api ?? '');
  vi.stubEnv('E2E_VENV', env.venv ?? '');
  return import('../../e2e/config.js');
}
afterEach(() => vi.unstubAllEnvs());

describe('e2e/config.js', () => {
  it('has the usual ports, and takes others', async () => {
    expect((await load()).E2E_PORTS).toEqual({ WEB: 5174, API: 8000 });
    expect((await load({ web: '5184', api: '8010' })).E2E_PORTS).toEqual({ WEB: 5184, API: 8010 });
  });

  it.each(['80a', '80.5', '-1', '0', '65536', '1e3', '8010; true'])(
    'refuses the port %j, and says which',
    async (port) => {
      await expect(load({ web: port })).rejects.toThrow(
        `E2E_WEB_PORT must be a whole number from 1 to 65535, not "${port}"`
      );
      await expect(load({ api: port })).rejects.toThrow('E2E_API_PORT must be');
    }
  );

  it.each(['venv', '/tmp/my venv', "/tmp/it's", '/tmp/$HOME`id`"x"'])(
    'the shell reads the venv path %j as it is',
    async (venv) => {
      const { manageCommand } = await load({ venv });
      const script = `source() { printf %s "$1"; }; python() { :; }; ${manageCommand('check')}`;
      expect(execFileSync('/bin/bash', ['-c', script], { encoding: 'utf8' })).toBe(
        `${venv}/bin/activate`
      );
    }
  );
});

/**
 * Pairing with the Lifeboat app, in settings (E6). Off until the user turns
 * it on, which is the moment the browser is asked to let Lifeboat talk to a
 * native app (constitution 7).
 */
import { useEffect } from 'preact/hooks';
import { request } from '../../../bus/bus';
import type { PairingState } from '../../../background/pairing';
import { browserId, browserName } from '../../../platform/browser-id';
import { nativeTransport } from '../../../platform/capabilities';
import { requestAccess } from '../../../platform/permissions';
import { KEYS } from '../../../storage/keys';
import { Section, SettingRow, Switch } from '../SettingsView';
import type { PanelContext } from '../slots';
import { contribute, registerModuleInfo } from '../slots';
import { useKey } from './shared';

const unpaired = (): PairingState => ({ enabled: false, status: 'off', appVersion: null, product: null, lastError: null, lastConnectedAt: null, adopted: false, syncedHash: null, sentAt: null });

/** What the status means, in plain words. */
export function pairingStatusText(state: PairingState): string {
  const app = state.product === 'windows' ? 'Lifeboat for Windows' : state.product === 'mac' ? 'Lifeboat for Mac' : 'the Lifeboat app';
  switch (state.status) {
    case 'off':
      return 'Not paired. Lifeboat in this browser works by itself.';
    case 'connecting':
      return 'Looking for the Lifeboat app…';
    case 'waitingForApp':
      return 'The Lifeboat app is not running. Pairing resumes by itself when you open it; until then everything here works as before.';
    case 'awaitingConfirmation':
      return 'Waiting for you to say yes in the Lifeboat app.';
    case 'paired':
      return `Paired with ${app}${state.appVersion ? ` ${state.appVersion}` : ''}.`;
    case 'declined':
      return 'Pairing was declined in the Lifeboat app. Turn this on again to ask once more.';
    case 'hostMissing':
      return 'The browser could not find the Lifeboat app. Install it and open it once, then turn this on again. Everything here keeps working without it.';
    case 'needsPermission':
      return 'The browser has not been allowed to talk to the Lifeboat app. Turn this on again and choose Allow.';
    case 'versionMismatch':
      return 'The Lifeboat app is newer than this extension and they cannot talk yet. Update the extension. Both keep working on their own.';
    case 'disconnected':
      return 'The Lifeboat app went away. Lifeboat carries on by itself with all your data, and looks for the app again every 30 seconds.';
  }
}

/** Safari has no open line to the app: while a Lifeboat page is open, it asks for news once a second. */
function usePoll(active: boolean): void {
  useEffect(() => {
    if (!active) return undefined;
    const timer = setInterval(() => void request('pairing.poll', {}).catch(() => undefined), 1000);
    return () => clearInterval(timer);
  }, [active]);
}

function Poller() {
  const state = useKey<PairingState>(KEYS.pairing, unpaired);
  usePoll(state.enabled && nativeTransport() === 'poll');
  return null;
}

function PairingSettings({ context }: { context: PanelContext }) {
  const state = { ...unpaired(), ...useKey<PairingState>(KEYS.pairing, unpaired) };
  const transport = nativeTransport();
  usePoll(state.enabled && transport === 'poll');
  const turn = (on: boolean): void => {
    // The browser's prompt has to come straight from this click.
    const asking = on ? requestAccess('nativeMessaging') : Promise.resolve(true);
    void context.run(async () => {
      if (!(await asking)) {
        context.notify('The browser did not allow Lifeboat to talk to the app, so pairing stays off.');
        return;
      }
      await request('pairing.setEnabled', { on });
    });
  };
  return (
    <Section id="pairing" title="Lifeboat app">
      <SettingRow
        title="Pair with the Lifeboat app"
        note={`The app then shows and controls the tabs of ${browserName(browserId())} beside your other browsers, and keeps your Spaces, pins and settings the same in both.`}
        limit={
          transport === 'poll'
            ? 'In this browser the extension talks only to the Lifeboat app it came with, and asks it for news once a second while the sidebar is open.'
            : 'Turning this on is when the browser asks to let Lifeboat exchange messages with the app on this computer. Nothing leaves the computer. Without the app, or with this off, everything in the sidebar works the same.'
        }
        control={<Switch checked={state.enabled && state.status !== 'declined'} label="Pair with the Lifeboat app" onChange={turn} />}
      />
      <p class="hint" role="status" data-testid="pairing-status" data-status={state.status}>
        {pairingStatusText(state)}
      </p>
    </Section>
  );
}

export function registerPairing(): void {
  registerModuleInfo({
    id: 'pairing',
    title: 'Pairing with the Lifeboat app',
    description: 'Lets the Lifeboat app on this computer show and control this browser’s tabs and share your Spaces and pins.',
    requires: ['nativeMessaging'],
    limit: () => 'Pairing starts only when you turn it on under “Lifeboat app” below. Lifeboat here never depends on the app: if the app is closed or removed, nothing in the sidebar changes.',
  });
  contribute({ id: 'pairing.settings', module: 'pairing', requires: ['nativeMessaging'], slot: 'settings.sections', render: ({ context }) => <PairingSettings context={context} /> });
  contribute({ id: 'pairing.poller', module: 'pairing', requires: ['nativeMessaging'], slot: 'sidebar.top', render: () => <Poller /> });
}

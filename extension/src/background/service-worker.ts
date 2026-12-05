/**
 * The service worker. It is event-driven and keeps no state in memory: this
 * file only adds listeners, synchronously, every time the worker starts.
 * Each listener reads what it needs from storage, acts, and writes back, so
 * the worker can be stopped and started between any two events (build
 * document section 8; constitution 9).
 */
import { installCoreEvents } from './core-events';
import { FEATURES } from './features';
import { installRuntime } from './runtime';

installCoreEvents();
installRuntime(FEATURES);

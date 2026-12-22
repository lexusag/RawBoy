import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { createLeaveGuard } from '../ui/common/leaveGuard';
import { PackerApp } from './PackerApp';
import { PackerStore } from './PackerStore';
import '../styles.css';
import './packer.css';
import './page.css';

const store = new PackerStore();
// The browser asks before the tab goes away while files are being packed.
const leaveGuard = createLeaveGuard(() => store.getState().running);
store.subscribe(leaveGuard.refresh);

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <PackerApp store={store} />
  </StrictMode>,
);

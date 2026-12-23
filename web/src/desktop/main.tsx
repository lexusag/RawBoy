import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { CrashBoundary } from '@rawboy/viewer/ui';
import { crashes, packer, platform, shell } from './install';
import { App } from '../App';
import { desktopParts } from './DesktopShell';
import '../styles.css';

const desktop = desktopParts(shell, platform, packer, crashes);

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <CrashBoundary crashes={crashes}>
      <App desktop={desktop} />
    </CrashBoundary>
  </StrictMode>,
);

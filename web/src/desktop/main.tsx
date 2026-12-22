import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { packer, platform, shell } from './install';
import { App } from '../App';
import { desktopParts } from './DesktopShell';
import '../styles.css';

const desktop = desktopParts(shell, platform, packer);

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App desktop={desktop} />
  </StrictMode>,
);

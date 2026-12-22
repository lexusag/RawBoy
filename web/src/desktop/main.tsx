import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { platform, shell } from './install';
import { App } from '../App';
import { DesktopShell } from './DesktopShell';
import '../styles.css';

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App desktop={(app) => <DesktopShell shell={shell} platform={platform} app={app} />} />
  </StrictMode>,
);

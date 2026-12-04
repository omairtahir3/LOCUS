import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import { GoogleOAuthProvider } from '@react-oauth/google'
import './tokens.css'
import './index.css'
import App from './App.jsx'
import { applyTheme } from './hooks/useTheme'

// Before React mounts, not inside a component. Setting data-theme during the
// first render means one frame painted in the wrong theme, which on a
// dark-to-light switch is a white flash in a dark room.
applyTheme()

const clientId = import.meta.env.VITE_GOOGLE_CLIENT_ID || "454678423894-37c3svs59772gipj48k9qvfqbvfbas3u.apps.googleusercontent.com";

createRoot(document.getElementById('root')).render(
  <StrictMode>
    <GoogleOAuthProvider clientId={clientId}>
      <App />
    </GoogleOAuthProvider>
  </StrictMode>,
)

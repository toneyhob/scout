import { mount } from 'svelte'
// Brand fonts, self-hosted so SCOUT works offline and never waits on a CDN.
// IBM Plex Sans Thai covers both Thai and Latin (General Sans, the CI's Latin face, is not
// packaged for npm, so it is not used). Both families are SIL OFL 1.1.
import '@fontsource/ibm-plex-sans-thai/thai-400.css'
import '@fontsource/ibm-plex-sans-thai/thai-500.css'
import '@fontsource/ibm-plex-sans-thai/thai-600.css'
import '@fontsource/ibm-plex-sans-thai/latin-400.css'
import '@fontsource/ibm-plex-sans-thai/latin-500.css'
import '@fontsource/ibm-plex-sans-thai/latin-600.css'
import '@fontsource/jetbrains-mono/latin-400.css'
import '@fontsource/jetbrains-mono/latin-500.css'
import '@fontsource/jetbrains-mono/latin-600.css'
import './app.css'
import './lib/lang.svelte'
import App from './App.svelte'

mount(App, { target: document.getElementById('app')! })

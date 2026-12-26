# Patchs TackleCast-AppImage

Cibles : TackleCast **v3.0.0** (2026-12-26). Les patchs sont **applicatifs**
(règle `appimage-workflow.md` §« solutions officielles d'abord ») : aucun hook
quick-sharun ne peut les remplacer. Tous sont aussi de bons candidats de PR
upstream, car ils corrigent un comportement fautif hors AppImage.

Ordre d'application imposé dans `get-dependencies.sh`, avec vérification `grep`
après chaque patch : si upstream réécrit ces zones, le build casse franchement
au lieu de produire une AppImage silencieusement cassée.

## 0001 — settings et logs en XDG (obligatoire)

`src/settings.rs` (`settings_path()`) et `src/logger.rs` (`logs_dir()`)
écrivaient `tacklecast_settings.json` et `logs/` **à côté de l'exécutable**.
Dans une AppImage c'est le montage DwarFS en lecture seule, et un paquet
système est root-owned.

**Reproduit, pas supposé** (2026-11-04, conteneur Arch, dossier `chmod a-w`, `su tester`) :

```
failed to initialize logging: Permission denied (os error 13)
```

Les préférences échouaient silencieusement (`Settings::save()` renvoie l'erreur,
et le log qui aurait permis de la voir n'existait pas). Après patch, même test :
plus d'erreur, log dans `$XDG_STATE_HOME/tacklecast/logs/`.

Cibles : `$XDG_CONFIG_HOME/tacklecast/tacklecast_settings.json` et
`$XDG_STATE_HOME/tacklecast/logs/`, repli `$HOME/.config` / `$HOME/.local/state`,
puis dossier de l'exe si aucun `HOME`. Les builds debug gardent le comportement
upstream (`./logs`, `./…settings.json`) pour ne pas surprendre les développeurs.

Toujours nécessaire en v3.0.0 : `src/settings.rs:674` et `src/logger.rs:100`
utilisent encore `current_exe()` en release. À noter : v3.0.0 ajoute des écrits
optionnels à côté de l'exe pour les diagnostics de frame generation
(`recordings/`, `src/main.rs:826`, et `framegen_bench_report.json`,
`src/main.rs:474`) ; non couverts par ce patch.

## 0002 — icône de fenêtre sous Linux : SUPPRIMÉ (obsolète en v3.0.0)

En v2.2.0 le patch ajoutait `set_window_icon()` dans `src/main.rs` parce que
l'icône n'était appliquée que sous Windows. **Upstream v3.0.0 le fait
maintenant lui-même** : `src/ui.rs:222-231` décode `assets/icon.png` /
`assets/icon-classic.png` selon le thème et appelle
`window.set_window_icon(Some(icon))` sur toutes les plateformes. Le patch a été
retiré du dépôt ; il ne faut pas le réintroduire.

## 0003 — demander explicitement le backend Vulkan

`src/render.rs` demande `wgpu::Backends::all()` sous Linux. Le patch remplace ce
`all()` par `wgpu::Backends::VULKAN`. Ce n'est **pas** dire que le code upstream
est faux : en natif il marche. C'est rendre l'empaquetage **reproductible**.

En v3.0.0 l'API wgpu est passée à wgpu 29 :
`wgpu::Instance::new(wgpu::InstanceDescriptor { backends: …, ..InstanceDescriptor::new_with_display_handle(...) })`.
Le patch est réécrit pour cette API. `WGPU_BACKEND` ne peut pas remplacer le
patch : wgpu 29 ne lit cette variable que via `InstanceDescriptor::with_env()` /
`from_env()`, et l'app appelle `new_with_display_handle` sans `with_env()`
(vérifié dans les sources wgpu 29.0.4).

### La chaîne réelle, vérifiée brique par brique (mesures wgpu 24 / v2.2.0)

1. Avec `all()`, wgpu essaie GL en plus de Vulkan. Sous X11 le backend GL crée une
   instance EGL, donc le binaire **charge `libEGL.so.1`** au démarrage.
   Mesuré : `file=libEGL.so.1; dynamically loaded by …/cross-libc-dlopen.so`.
2. quick-sharun collecte les `dlopen` en lançant le binaire avec `LD_DEBUG=libs`
   (`Collecting dlopen libraries via LD_DEBUG=libs...`). Il voit donc EGL, GLX,
   GLdispatch et **les embarque** - logs de build : `libEGL.so.1 -> AppDir/lib/…`.
3. Au runtime, EGL est présent dans l'AppDir : wgpu recrée un backend GL. Avec
   `PowerPreference::HighPerformance`, wgpu classe les adaptateurs
   (`wgpu-core/src/instance.rs:377-392`) :

   ```
   DiscreteGpu 1 | IntegratedGpu 2 | Other 3 | VirtualGpu 4 | Cpu 5
   ```

   softpipe (GL) est `Other`=3, lavapipe (Vulkan) est `Cpu`=5. **GL gagne**, et
   wgpu 24 meurt alors sur son propre chemin de validation interne : la feature
   `indirect-validation` est forcée par wgpu (`wgpu/Cargo.toml:145-149`), gardée
   seulement par `INDIRECT_EXECUTION` (`device/resource.rs:221`), que le backend
   GL accorde dès OpenGL 3.1 (`wgpu-hal/src/gles/adapter.rs:483`) alors que la
   validation crée un pipeline compute (4.3).

   Résultat observable : `Parent device is lost`.

En résumé : l'AppImage **s'auto-empoisonne**. L'app charge EGL, l'empaqueteur
l'embarque, et EGL rend le backend GL permanent - donc préféré au Vulkan qui
fonctionne.

⚠️ En v3.0.0 (wgpu 29), la préférence GL et le bug `indirect-validation` exacts
sont **à re-mesurer** : le patch reste en place car `Backends::all()` est
toujours là et wgpu 29 garde `gles` par défaut, mais le symptôme précis peut
avoir changé.

### Pourquoi le patch est le bon point de coupe

Un binaire nu ne charge jamais EGL (`readelf -d` : ni libEGL ni libGL) et
n'énumère qu'**un** adaptateur :

```
Instance::new: created Vulkan backend     <- GL absent
Found 1 compatible adapters: llvmpipe (Vulkan)
```

Avec le patch, l'AppImage se comporte comme le binaire nu : GL n'est jamais
demandé, donc jamais chargé, donc jamais déployé. Vérifié sur les logs de build :
`libEGL` apparaît 4 fois dans les builds sans patch, **0 fois** avec.

### Alternative écartée

`DEPLOY_OPENGL=0` ne suffit pas : la collecte `LD_DEBUG` embarque EGL de toute
façon (`quick-sharun.sh:1306` déploie dri/gbm/gallium dès `DEPLOY_VULKAN=1`, et
la collecte ajoute le reste). `WGPU_BACKEND=vulkan` ne fonctionne pas non plus :
wgpu ne lit cette variable que dans `Backends::with_env()` (ou
`InstanceDescriptor::with_env()`), que l'app n'appelle pas. Enfin,
`CROSS_LIBC_DLOPEN=0` supprimerait la collecte de l'hôte et casserait les
drivers de l'utilisateur.

### Mesures (v2.2.0 / wgpu 24)

| Configuration | Résultat |
|---|---|
| binaire nu | 1 adaptateur (Vulkan), rend |
| AppImage sans patch | 2 adaptateurs, GL choisi, `Parent device is lost` |
| AppImage avec patch | GL jamais chargé, 0 lib EGL déployée, rend 44-57 fps |

Validé en CI réelle : run vert avec `Rendered 44.6 fps`.

## Vérifications faites avant de figer les patchs (2026-12-26, v3.0.0)

- Les deux patchs s'appliquent proprement (`git apply --check`) sur un clone
  vierge du tag `v3.0.0`.
- `cargo fmt --all --check` OK après application (dans `get-dependencies.sh`).
- Build complet + AppImage OK dans le conteneur CI (`ghcr.io/pkgforge-dev/archlinux`
  + script `anylinux-setup-action`), sans ICD Vulkan hôte :
  `./TackleCast-3.0.0-anylinux-x86_64.AppImage --test-nv12` sous Xvfb →
  `render summary: 144.1 rendered fps, 48.8 uploaded fps`.
  Logs/settings bien écrits sous `XDG_STATE_HOME` / `XDG_CONFIG_HOME` (0001).

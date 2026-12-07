# Compilar Darter para Linux sin tener Linux

Flutter **no puede compilar para Linux desde Windows** (no hay compilación cruzada de escritorio): hay que compilar
en un Linux real. Tienes tres caminos:

## 1) GitHub Actions (recomendado, gratis en repos públicos)
Ya está incluido en `distribution/.github/workflows/release.yml`: al subir una etiqueta (`git tag v1.0.1 && git push origin v1.0.1`)
GitHub compila Windows **y** Linux y sube a la release `Darter-1.0.1-linux-x64.tar.gz`.
El actualizador usa el archivo cuyo nombre contiene `linux`.

## 2) WSL2 (Linux dentro de Windows, para compilar y probar en tu PC)
En PowerShell (como administrador), una vez:
```
wsl --install -d Ubuntu
```
Reinicia, abre **Ubuntu** y ejecuta:
```
sudo apt update
sudo apt install -y git curl unzip xz-utils zip libglu1-mesa clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libstdc++-12-dev
git clone https://github.com/flutter/flutter.git -b stable ~/flutter
echo 'export PATH="$HOME/flutter/bin:$PATH"' >> ~/.bashrc && source ~/.bashrc
flutter config --enable-linux-desktop
```
Copia el proyecto **al disco de Linux** (no compiles dentro de `/mnt/c/...`: es muy lento):
```
mkdir -p ~/darter && cd ~/darter
rsync -a --exclude build --exclude .dart_tool --exclude windows /mnt/c/RUTA/A/TU/PROYECTO/ .
flutter pub get
flutter build linux --release
```
El resultado queda en `build/linux/x64/release/bundle/` (ejecuta `./darter`; en Windows 11 la ventana aparece gracias a WSLg).
Para llevarte el paquete a Windows:
```
tar -C build/linux/x64/release/bundle -czf /mnt/c/Users/TU_USUARIO/Desktop/Darter-linux-x64.tar.gz .
```

## 3) Máquina virtual
Ubuntu en VirtualBox / Hyper-V y los mismos comandos de arriba.

---

## ⚠️ El editor (Monaco) en Linux
Monaco corre dentro de un WebView. El plugin estable `flutter_inappwebview` no trae soporte para Linux; existe un paquete
aparte, `flutter_inappwebview_linux`, todavía en beta, que además exige librerías del sistema que la mayoría de las distros no traen.
Por eso, en Linux Darter usa un **editor de respaldo** (texto plano con tu fuente y tema, sin resaltado de sintaxis, sin autocompletado visual ni diff).
Todo lo demás (explorador, terminal, Git, depurador por consola, pruebas, dependencias, actualizador…) funciona igual.

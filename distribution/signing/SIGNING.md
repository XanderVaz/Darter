# Firma digital de Darter (Windows)

> Datos verificados en noviembre de 2026. Las condiciones y precios cambian: confírmalos antes de pagar.

## ¿Para qué sirve?
1. **Windows deja de mostrar "Editor desconocido"** y SmartScreen se vuelve menos agresivo con tu instalador.
2. **Integridad**: el usuario (y el actualizador de Darter) puede comprobar que el archivo es tuyo y no fue alterado.
3. Smart App Control de Windows 11 es más estricto con programas sin firma.

**Importante:** firmar es necesario pero **no hace desaparecer el aviso al instante**. Desde marzo de 2024 Microsoft trata igual a los certificados EV y OV: la reputación de SmartScreen se acumula con las descargas. Verás el aviso cada vez menos conforme más gente instale tus versiones firmadas con la misma identidad.

## Reglas actuales (2026)
- La clave privada **debe vivir en hardware** (token USB o HSM en la nube) desde junio de 2023. Ya no se entregan archivos `.pfx` descargables → por eso en CI se usa un servicio en la nube.
- Los certificados duran **máximo ~460 días** (desde marzo de 2026): hay que renovar cada ~15 meses.
- **Siempre con sello de tiempo** (los scripts ya lo usan): así la firma sigue siendo válida aunque el certificado venza.

## Opciones
| Opción | Costo aprox. | Quién puede | CI (GitHub Actions) |
|---|---|---|---|
| **A. Azure Artifact Signing** (antes *Trusted Signing*) | ~US$ 9.99/mes (5 000 firmas) | Organizaciones de EE.UU., Canadá, UE y Reino Unido; **personas solo de EE.UU. y Canadá** | Sí, acción oficial |
| **B. Certificado de una CA** (p. ej. SSL.com **IV** para personas sin empresa; OV para empresas) | cientos de US$/año (+ plan en la nube si quieres firmar desde CI) | Casi cualquier país, con verificación de identidad | Con token USB (local) o servicio en la nube del proveedor |
| **C. SignPath Foundation** | gratis | Solo proyectos de código abierto que cumplan sus requisitos | Sí |
| **D. Microsoft Store (MSIX)** | cuota de desarrollador | Cualquiera con cuenta de desarrollador | El Store firma por ti (sin avisos de SmartScreen) |
| **E. Sin firmar** | 0 | Todos | — (el usuario pulsa "Más información → Ejecutar de todas formas") |

**Recomendación:** si cumples la elegibilidad, **A** (barata, sin token, integrada en CI). Si no, **B con IV** (persona) u OV (empresa), o **D** si prefieres no gestionar certificados.

---

## Camino A — Azure Artifact Signing (recomendado)
1. Crea una cuenta de Azure con suscripción.
2. En la suscripción registra el proveedor de recursos **`Microsoft.CodeSigning`**.
3. Crea una **cuenta de Artifact Signing** (elige región; define tu *endpoint*, p. ej. `https://eus.codesigning.azure.net/`). Plan **Basic**.
4. **Validación de identidad** (persona u organización): el nombre debe coincidir exactamente con tu documento oficial. Las personas usan Microsoft Entra Verified ID con la app Authenticator.
5. Crea un **Perfil de certificado** de tipo **Public Trust**.
6. En Microsoft Entra ID crea un **registro de aplicación** y agrégale una **credencial federada** para GitHub:
   - Escenario: *GitHub Actions deploying Azure resources*
   - Organización: tu usuario · Repositorio: `darter` · Tipo de entidad: **Environment** · Nombre: `release`
7. En tu cuenta de Artifact Signing → *Control de acceso (IAM)* asigna a esa aplicación el rol **Certificate Profile Signer** (aparece como *Trusted Signing Certificate Profile Signer* o *Artifact Signing Certificate Profile Signer*).
8. En GitHub → Settings → Secrets and variables → Actions:
   - **Secrets**: `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`
   - **Variables**: `SIGNING_PROVIDER` = `azure`, `AZURE_SIGNING_ENDPOINT`, `AZURE_SIGNING_ACCOUNT`, `AZURE_SIGNING_PROFILE`
9. Copia `.github/workflows/release.yml` a tu repo y publica una etiqueta (`git tag v1.0.1 && git push origin v1.0.1`). El flujo firma `darter.exe`, empaqueta, crea el instalador, lo firma y **verifica** ambas firmas (si alguna no es válida, la publicación falla).

Para firmar a mano desde tu PC: instala `winget install -e --id Microsoft.Azure.ArtifactSigningClientTools`, copia `azure-metadata.example.json` → `azure-metadata.json`, completa los datos y ejecuta `sign-local.ps1 -Mode azure -Files <archivo>`.

## Camino B — Certificado de una CA
1. Compra un certificado de firma de código (IV si eres persona, OV si eres empresa) y completa la verificación de identidad.
2. La clave llega en un **token USB** (o la activas en el servicio en la nube del proveedor).
3. Con el token conectado: obtén la huella (`certutil -user -store My`) y ejecuta
   `.\sign-local.ps1 -Mode thumbprint -Thumbprint "<huella>" -Files build\windows\x64\runner\Release\darter.exe`
4. Firma **primero el .exe**, luego crea el .zip/instalador (`flutter build` → firmar → comprimir → instalador → firmar el instalador) y sube los archivos a la release.
5. Para automatizar en GitHub Actions necesitas el servicio en la nube del proveedor; sigue su documentación y agrégalo en el hueco marcado del `release.yml`.

## Probar sin gastar nada
`.\sign-local.ps1 -Mode selfsigned` crea un certificado de pruebas, firma tu `.exe` y lo marca como válido **solo en tu equipo**. Sirve para ensayar el proceso y la verificación del actualizador. **No** quita avisos a otros usuarios.

## Que el actualizador verifique tu firma
En `lib/app_info.dart` define `kExpectedSigner` con parte del *Subject* de tu certificado:
```
(Get-AuthenticodeSignature .\darter.exe).SignerCertificate.Subject
→ CN=Tu Nombre, O=..., C=...        →   const kExpectedSigner = 'CN=Tu Nombre';
```
Con eso, Darter **rechaza** cualquier actualización (zip, .exe o .msi) cuya firma no sea válida o no sea de ese editor. Déjalo vacío (`''`) mientras no firmes. En **Ayuda → Acerca de** verás la fila **Firma digital** de la app instalada.

## Consejos para ganar reputación en SmartScreen
- Firma **siempre** con la misma identidad y no cambies el nombre de los archivos entre versiones.
- Publica solo en tus Releases oficiales (mismo enlace estable).
- Si un archivo firmado se marca como falso positivo, envíalo a Microsoft: https://www.microsoft.com/wdsi/filesubmission

## Seguridad
- **Nunca** subas certificados, `.pfx`, tokens ni contraseñas al repositorio. Usa secretos de GitHub y OIDC.
- Activa la protección de la rama principal y limita quién puede crear etiquetas `v*`.
- Apunta la fecha de caducidad del certificado (≈ cada 15 meses).

## Otros sistemas
macOS requiere un Apple Developer ID y *notarización* si algún día publicas allí; Linux no exige firma.

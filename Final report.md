# Rapport de Projet — Cryptographic Engineering 2026

## Partie A : Optimisation de SHAKE256 sur Arm Cortex-M4

### 1. Introduction et Choix du Sujet

Pour la première partie du projet (Cryptographie Classique), le choix s'est porté sur l'optimisation de la fonction de hachage à sortie extensible **SHAKE256** (standard FIPS 202) sur microcontrôleur **STM32F407VG** (architecture Arm Cortex-M4).

L'objectif principal est de réécrire la fonction centrale de permutation **Keccak-$f[1600]$** (`KeccakF1600_StatePermute`) en langage d'assemblage Armv7E-M afin de maximiser la vitesse d'exécution (réduction du nombre de cycles d'horloge) par rapport à l'implémentation de référence en C, tout en respectant strictement les contraintes suivantes :

* **Limite de taille binaire :** Le code compilé de la permutation ne doit pas dépasser **4 096 octets** (interdisant le déroulage complet des 24 tours).


* **Exécution à temps constant (Constant-Time) :** Absence totale de branchements conditionnels ou d'accès mémoire dépendant de données secrètes afin de prévenir les attaques par canaux auxiliaires temporels.


* **Conformité fonctionnelle :** Validation complète des vecteurs de test sous émulation QEMU et sur la carte physique STM32F407.



---

### 2. Mise en Place de l'Environnement et Protocole de Mesure Matérielle

#### 2.1 Configuration de la chaîne de compilation (Toolchain)

Le développement est effectué sous **Ubuntu 22.04 LTS (via WSL2 sur Windows)** avec la suite d'outils `gcc-arm-none-eabi` (version 10.3.1), l'émulateur `qemu-system-arm` et l'utilitaire de flashage `stlink-tools`.

Lors de la compilation initiale pour la cible matérielle (`PLATFORM=stm32`), une incompatibilité est apparue avec l'éditeur de liens (`ld`) de GCC 10.3 concernant l'option `--no-warn-rwx-segments` (introduite à partir de binutils 2.39). La suppression de ce drapeau dans `common/stm32f407.mk` a permis de générer l'image binaire `bin/stm32f407.bin` sans erreur.

#### 2.2 Flashage et Lecture des Cycles sur STM32F407VG

L'émulation sous QEMU permettant uniquement de vérifier la justesse fonctionnelle et l'empreinte mémoire (les compteurs de cycles n'étant pas représentatifs du matériel réel), le protocole suivant a été mis en place pour mesurer les performances réelles :

1. **Transfert USB sous WSL2 :** Utilisation de `usbipd-win` depuis Windows PowerShell pour attacher l'interface de débogage **ST-LINK/V2** ainsi que l'adaptateur série **USB-TTL** à l'environnement Ubuntu.
2. **Flashage du firmware :** Programmation de la mémoire flash du microcontrôleur à l'adresse `0x8000000` via `make flash-stm32 PLATFORM=stm32`.


3. **Câblage UART externe :** Sur la carte **STM32F407G-DISC1**, les broches UART du ST-LINK n'étant pas reliées directement au microcontrôleur, un convertisseur USB-TTL externe a été connecté sur l'interface **USART2** :
* **GND** $\rightarrow$ **GND** (masse commune)
* **RXD** (fil blanc) $\rightarrow$ **PA2** (TX de la carte)
* **TXD** (fil vert) $\rightarrow$ **PA3** (RX de la carte)
* *(Le fil d'alimentation 5V est laissé débranché, la carte étant déjà alimentée par le port Mini-USB).*


4. **Acquisition des logs :** Ouverture d'un terminal série via `picocom` à **115 200 bauds** (`/dev/ttyUSB0`) et déclenchement d'un redémarrage matériel (bouton *RESET*) pour relever les compteurs de cycles matériels (DWT).

---

### 3. Résultats de Référence (Baseline C)

Avant toute optimisation en assembleur, l'implémentation de référence en C a été évaluée sur la carte STM32F407VG. Tous les vecteurs de test FIPS 202 ont été validés avec succès (`✓ SHAKE256 test vector PASSED`).

| Métrique mesurée | Implémentation C (Baseline) | Contrainte / Objectif |
| --- | --- | --- |
| **Cycles `SHAKE256` (complet)** | **304 294 cycles** | Minimiser |
| **Cycles `KeccakF1600_StatePermute**` | **19 730 cycles** | Minimiser (~822 cycles/tour en C) |
| **Utilisation de la pile (`SHAKE256`)** | **900 octets** | Informatif |
| **Utilisation de la pile (`KeccakF1600`)** | **292 octets** | Informatif |
| **Taille du code (`shake256.c.o`)** | **5 316 octets** | Permutation ASM **< 4 096 octets**

 |

#### Analyse du goulot d'étranglement

Avec **19 730 cycles** par permutation (soit environ **822 cycles par tour** sur 24 tours), `KeccakF1600_StatePermute` constitue le principal goulot d'étranglement de SHAKE256. Ce coût élevé s'explique par l'architecture 32 bits du Cortex-M4 : chaque mot de 64 bits de l'état Keccak nécessite deux registres 32 bits, obligeant le compilateur C à multiplier les instructions de décalage/masquage pour émuler les rotations 64 bits de l'étape $\rho$ ainsi que les accès mémoire sur la pile face au nombre limité de registres disponibles (`r0`–`r12`).

### 4. Plan d'Action d'Optimisation

1. **Intégration Assembleur :** Création du fichier `KeccakF1600_StatePermute.s` et mise à jour du `Makefile`.
2. **Portage Fonctionnel (v1) :** Traduction directe des 24 tours en assembleur ARMv7E-M (gestion 64 bits sur registres 32 bits) et validation des vecteurs de test.
3. **Bit-Interleaving (v2) :** Séparation de l'état en bits pairs et impairs pour exploiter le *Barrel Shifter* (`ROR` en 1 cycle) lors de l'étape $\rho$.
4. **Optimisation Mémoire & Pipeline (v3) :** Utilisation d'un double tampon sur la pile (ping-pong sur 2 tours) et ordonnancement des instructions `LDR`/`STR` pour réduire la pression sur les registres.
5. **Validation & Bilan :** Vérification des contraintes (< 4 096 octets, exécution temps constant) sur STM32F407VG et comparaison des cycles avec l'état de l'art.

### 5. Première Implémentation Assembleur (Version v1 — Portage 1:1)

#### 5.1 Architecture et Choix d'Implémentation
La première version en langage d'assemblage (`KeccakF1600_StatePermute.S`) consiste en une traduction directe et structurée de la boucle à 2 tours de la référence C vers le jeu d'instructions **ARMv7E-M** :
* **Gestion des mots 64 bits sur architecture 32 bits :** Chaque voie de l'état (`uint64_t`) est manipulée par paires de registres 32 bits `(lo, hi)` à l'aide des instructions d'accès mémoire double mot `LDRD` et `STRD`.
* **Double tampon sur la pile (Ping-Pong) :** Deux tampons d'état de 200 octets (`A` et `E`) sont alloués sur la pile afin d'alterner les lectures et écritures sur 12 itérations de 2 tours (24 tours au total), tout en conservant les 5 parités de colonnes `BCa..BCu` dans les registres `r2` à `r11`.
* **Optimisation de l'étape non-linéaire $\chi$ :** Utilisation de l'instruction matérielle `BIC` (*Bit Clear*, calculant `Rn & ~Rm` en un seul cycle) pour fusionner l'inversion et le ET logique.
* **Respect des contraintes :** Le code s'exécute strictement en **temps constant** (aucun branchement conditionnel ni adresse mémoire dépendant de l'état) et reste sous le seuil maximal de **4 096 octets** grâce à l'encapsulation des étapes répétitives dans des macros assembleur.

---

#### 5.2 Résultats Mesurés sur STM32F407VG (Baseline C vs ASM v1)

Après validation fonctionnelle sous QEMU et sur la carte matérielle (`✓ SHAKE256 test vector PASSED`), les performances suivantes ont été relevées :

| Métrique mesurée | Baseline C | Assembleur v1 (Portage 1:1) | Gain / Évolution |
| :--- | :---: | :---: | :---: |
| **Cycles `SHAKE256` (complet)** | 304 294 | **285 399** | **-18 895 cycles (-6,2 %)** |
| **Cycles `KeccakF1600_StatePermute`** | 19 730 | **18 466** | **-1 264 cycles (-6,4 %)** |
| **Taille binaire (`KeccakF1600`)** | 5 316 octets (`shake256.c.o`) | **3 776 octets** (`KeccakF1600_StatePermute.S.o`) | **Conforme (< 4 096 octets)** |
| **Pile (`KeccakF1600`)** | 292 octets | **492 octets** | +200 octets (double tampon) |
| **Pile (`SHAKE256`)** | 900 octets | **1 100 octets** | +200 octets |

---

#### 5.3 Analyse et Limite de la Version v1
Cette première étape permet de réduire le temps d'exécution de `KeccakF1600_StatePermute` de **1 264 cycles (-6,4 %)** tout en validant l'intégration dans la chaîne de compilation et en respectant la contrainte de taille binaire (**3 776 octets < 4 096 octets**).

Toutefois, ce gain reste limité par la représentation classique des mots de 64 bits : chaque rotation circulaire de l'étape $\rho$ nécessite encore **5 instructions** de décalage et de masquage croisés (`LSL`, `LSR`, `ORR`) entre les deux moitiés 32 bits. Le passage à une **représentation entrelacée par bits (*Bit-Interleaving*)** en Version v2 permettra d'exploiter directement le *Barrel Shifter* du Cortex-M4 (`ROR` en 1 cycle).

### 6. Deuxième Optimisation : Représentation Entrelacée (*Bit-Interleaving* — Version v2)

#### 6.1 Principe de l'Entrelacement par Bits
Pour contourner la limitation des rotations 64 bits sur une architecture 32 bits, chaque voie `uint64_t` est convertie en entrée en deux mots de 32 bits regroupant respectivement les **bits d'indices pairs** ($b_0, b_2, \dots, b_{62}$) et les **bits d'indices impairs** ($b_1, b_3, \dots, b_{63}$) via des masques SWAR (`0x55555555`, `0x33333333`, `0x0F0F0F0F`, `0x00FF00FF`).

Cette représentation permet d'exploiter directement le *Barrel Shifter* du Cortex-M4 :
* Une rotation circulaire 64 bits d'un décalage pair $2k$ se réduit à deux instructions `ROR` 32 bits de $32 - k$ exécutées en un seul cycle.
* Le calcul de `Da..Du` dans l'étape $\theta$ passe de 30 instructions à 10 instructions grâce à la fusion de `ROR #31` dans `EOR`.

#### 6.2 Résultats Mesurés (Version v2)
* **Cycles `KeccakF1600_StatePermute` :** **17 892 cycles** (-1 838 cycles / -9,3 % par rapport à la référence C).
* **Cycles `SHAKE256` :** **276 789 cycles** (-27 505 cycles / -9,0 %).
* **Taille binaire (`KeccakF1600_StatePermute.S.o`) :** **3 568 octets** (gain de 208 octets par rapport à la v1, largement sous la limite des 4 096 octets).
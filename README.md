# 🏥 Projet MutuelleProtect - Pipeline AssurSanté 360

## 📌 Description du Projet

Pipeline de données end-to-end pour analyser le **Reste à Charge (RAC)** des patients en croisant :
- 🏥 **Données de remboursements** : Prestations santé du mainframe (CSV Legacy)
- 📱 **Simulations digitales** : Logs de l'application mobile (JSON NDJSON)
- 📋 **Référentiel contrats** : Master data adhérents et familles (AVRO)

**Entreprise fictive** : MutuelleProtect

**Objectif métier** : Comparer le Reste à Charge réel des patients vs les simulations effectuées dans l'app mobile, par gamme de contrat (Essentiel/Confort/Premium).

---

## 🏗️ Architecture des Données

### Architecture Medallion (Bronze → Silver → Gold)

```
┌─────────────────────────────────────────────────────────────┐
│                    AWS S3 LANDING ZONE                      │
│  • flux_liq_soins_20251217.csv (CSV ISO-8859-1)            │
│  • app_simulations_v1.json (NDJSON)                         │
│  • contrats_famille_full.avro (AVRO)                        │
└────────────────────────┬────────────────────────────────────┘
                         │ Storage Integration
                         ↓
┌─────────────────────────────────────────────────────────────┐
│              S3_MUTUELLE_STAGE (External Stage)             │
│  • Connexion sécurisée via IAM Role                         │
│  • Accès aux 3 dossiers : /soins/, /logs/, /contrats/      │
└────────────────────────┬────────────────────────────────────┘
                         │ COPY INTO (Pipeline Batch Manuel)
         ┌───────────────┼───────────────┐
         │               │               │
         ↓               ↓               ↓
   ┌──────────┐   ┌──────────┐   ┌──────────┐
   │  /soins/ │   │  /logs/  │   │/contrats/│
   └────┬─────┘   └────┬─────┘   └────┬─────┘
        │              │              │
        │ Via table    │ Direct       │ Direct
        │ temporaire   │              │
        ↓              ↓              ↓
┌─────────────────────────────────────────────────────────────┐
│                  BRONZE SCHEMA (RAW DATA)                   │
├─────────────────────────────────────────────────────────────┤
│  📊 RAW_SOINS          • NIR haché via staging temporaire  │
│                         • SHA-256 appliqué à l'ingestion   │
│                                                              │
│  📊 RAW_LOGS           • JSON stocké en STRING             │
│                                                              │
│  📊 RAW_CONTRATS       • AVRO stocké en VARIANT            │
└────────────────────────┬────────────────────────────────────┘
                         │ SQL Transformations
                         ↓
┌─────────────────────────────────────────────────────────────┐
│               SILVER SCHEMA (CLEANED DATA)                  │
├─────────────────────────────────────────────────────────────┤
│  ✨ SILVER_SOINS       • Dates validées, RAC calculé       │
│                         • Code acte corrigé (CS/DEN/OPT)   │
│                         • Flags qualité (is_rac_suspect)   │
│                                                              │
│  ✨ SILVER_SIMULATIONS • JSON parsé, category=OPTICAL      │
│                         • Prix simulations validés         │
│                                                              │
│  ✨ SILVER_CONTRATS    • AVRO extrait, contrats ACTIVE     │
│                         • NIR main member haché            │
└────────────────────────┬────────────────────────────────────┘
                         │ Agrégation + Jointures
                         ↓
┌─────────────────────────────────────────────────────────────┐
│                  GOLD SCHEMA (DATAMART)                     │
├─────────────────────────────────────────────────────────────┤
│  💎 GOLD_ANALYSE_RAC_OPTIQUE                               │
│     • Agrégations par gamme de contrat                     │
│     • Comparaison simulé vs réel                           │
│     • KPIs métier (nb prestations, RAC moyen, etc.)       │
└─────────────────────────────────────────────────────────────┘
                  
```

---

## 📊 Dictionnaire des Données

### Table BRONZE.RAW_SOINS
| Colonne | Type | Description |
|---------|------|-------------|
| `id_prestation` | STRING | ID technique de la prestation (peut être dupliqué) |
| `nir_adherent_hash` | STRING(64) | NIR haché en SHA-256 (conformité HDS) |
| `date_acte` | STRING | Date de la prestation (format DD/MM/YYYY) |
| `code_acte` | STRING | Code CCAM (CS, OPT01, DEN05) |
| `montant_depense` | FLOAT | Montant total facturé |
| `base_remb_securite_sociale` | FLOAT | Base tarifaire Sécurité Sociale |
| `montant_vers_ro` | FLOAT | Part remboursée par la Sécu |
| `montant_vers_rc` | FLOAT | Part remboursée par la Mutuelle |
| `type_praticien` | STRING | GENERALISTE, DENTISTE, OPHTALMO |
| `_loaded_at` | TIMESTAMP | Date de chargement dans Snowflake |

### Table SILVER.SILVER_SOINS
| Colonne | Type | Description |
|---------|------|-------------|
| `prestation_NEW_id` | NUMBER | Clé technique unique (séquence 1, 2, 3...) |
| `id_prestation` | STRING | ID source conservé pour traçabilité |
| `nir_adherent_hash` | STRING(64) | NIR haché (64 caractères) |
| `date_acte` | DATE | Date convertie et validée |
| `code_acte` | STRING | Code CORRIGÉ selon type_praticien |
| `montant_depense` | FLOAT | Montant en valeur absolue (régularisations gérées) |
| `reste_a_charge` | FLOAT | RAC = dépense - (RO + RC), min 0 |
| `is_rac_suspect` | BOOLEAN | TRUE si RAC était négatif avant correction |
| `was_code_acte_corrected` | BOOLEAN | TRUE si code_acte a été corrigé |
| `is_duplicate_id` | BOOLEAN | TRUE si id_prestation apparaît plusieurs fois |
| `is_regularisation` | BOOLEAN | TRUE si montants sources étaient négatifs |

### Table SILVER.SILVER_SIMULATIONS
| Colonne | Type | Description |
|---------|------|-------------|
| `simulation_id` | NUMBER | Clé technique unique (séquence) |
| `trace_id` | STRING | ID de trace de la simulation |
| `contract_id` | STRING | ID du contrat |
| `category` | STRING | Catégorie (filtré sur OPTICAL) |
| `equipment_price` | FLOAT | Prix simulé de l'équipement |
| `timestamp_utc` | TIMESTAMP | Date/heure de la simulation |

### Table SILVER.SILVER_CONTRATS
| Colonne | Type | Description |
|---------|------|-------------|
| `NEW_id_contrat` | NUMBER | Clé technique unique (séquence) |
| `contract_id` | STRING | ID du contrat |
| `nir_main_member_hash` | STRING(64) | NIR du titulaire haché en SHA-256 |
| `offer_level` | STRING | Gamme : ESSENTIEL, CONFORT, PREMIUM |
| `subscription_date` | DATE | Date de souscription du contrat |

### Vue GOLD.GOLD_ANALYSE_RAC_OPTIQUE
| Colonne | Type | Description |
|---------|------|-------------|
| `gamme_contrat` | STRING | Niveau d'offre (ESSENTIEL/CONFORT/PREMIUM) |
| `nb_prestations_optique` | NUMBER | Nombre d'actes optiques remboursés |
| `prix_moyen_reel` | FLOAT | Prix moyen réel des prestations optiques |
| `rac_moyen` | FLOAT | Reste à charge moyen pour le patient |
| `nb_simulations` | NUMBER | Nombre de simulations effectuées dans l'app |
| `prix_moyen_simule` | FLOAT | Prix moyen simulé dans l'application |
| `ecart_simule_vs_reel` | FLOAT | Différence entre simulation et réalité |

---

## 🛡️ Stratégie de Qualité des Données

### Anomalies détectées et traitées

| Anomalie | Détection | Traitement | Impact |
|----------|-----------|------------|--------|
| **Dates invalides** | `TRY_TO_DATE()` retourne NULL | Exclusion | Lignes rejetées |
| **Dates futures** | `date > CURRENT_DATE()` | Exclusion | Lignes rejetées (ex: 01/01/2090) |
| **Montants NULL** | Exclusion | Lignes rejetées |
| **Montants négatifs** | Conversion en valeur absolue + flag | Lignes conservées avec `is_regularisation=TRUE` |
| **RAC négatif** | Remboursement > Dépense | RAC forcé à 0 + flag | Lignes conservées avec `is_rac_suspect=TRUE` |
| **Code/Praticien incohérent** | OPT01 par DENTISTE, etc. | Correction automatique + flag | Code corrigé selon praticien, `was_code_acte_corrected=TRUE` |
| **Doublons** | Même id_prestation + même données | Dédupliqué (garde dernier) | 1 ligne conservée |
| **JSON malformé** | Parse error | Exclusion avec `TRY_PARSE_JSON()` | Lignes rejetées |

### Règles métier appliquées

#### Calcul du Reste à Charge (RAC)
```sql
RAC = GREATEST(montant_depense - (montant_vers_ro + montant_vers_rc), 0)

Si RAC < 0 → RAC forcé à 0 ET is_rac_suspect = TRUE
```

#### Correction automatique CODE_ACTE ↔ TYPE_PRATICIEN
```sql
GENERALISTE → CS
OPHTALMO    → OPT01
DENTISTE    → DEN05
```

Si incohérence détectée (ex: OPT01 par DENTISTE), le code est corrigé automatiquement et `was_code_acte_corrected = TRUE`.

---

## 🔒 Sécurité & Conformité HDS

### Protection des données sensibles (RGPD)

✅ **NIR haché en SHA-256** dès l'ingestion :
- Méthode : Table staging temporaire → Hachage → Destruction staging
- Algorithme : `SHA2(nir_adherent, 256)` 
- Résultat : Hash de 64 caractères
- **Aucun NIR en clair** persisté dans la base

```sql
-- Méthode de hachage sécurisée
CREATE TEMPORARY TABLE RAW_SOINS_STAGING (nir_adherent STRING, ...);
COPY INTO RAW_SOINS_STAGING FROM @s3_stage;
INSERT INTO RAW_SOINS SELECT SHA2(nir_adherent, 256), ... FROM STAGING;
DROP TABLE RAW_SOINS_STAGING;  -- Destruction immédiate
```

✅ **Double hachage** :
- NIR haché dans `SILVER_SOINS` (depuis Bronze)
- NIR main member haché dans `SILVER_CONTRATS` (extraction AVRO)

✅ **Storage Integration AWS S3** :
- Bucket chiffré avec AWS KMS
- Role IAM dédié avec principe du moindre privilège
- Stage externe avec authentification sécurisée

✅ **Validation** :
```sql
-- Vérifier qu'aucun hash invalide n'existe
SELECT COUNT(*) FROM RAW_SOINS WHERE LENGTH(nir_adherent_hash) != 64;
-- Résultat attendu : 0
```

---

## 🚀 Exécution du Pipeline

### Type de pipeline
**Pipeline Batch Manuel** : Les données sont chargées **à la demande** via `COPY INTO`.

### Processus de chargement spécifique pour RAW_SOINS

Le chargement des soins utilise une **table staging temporaire** pour garantir la sécurité :

```sql
1. COPY INTO RAW_SOINS_STAGING  -- NIR en clair (temporaire)
2. INSERT INTO RAW_SOINS         -- Avec SHA2(nir, 256)
3. DROP TABLE RAW_SOINS_STAGING  -- Destruction immédiate
```

**Important** : Cette table temporaire n'apparaît pas dans le lineage Snowflake car elle est détruite après usage.

### Prérequis
- Snowflake account avec role SYSADMIN et ACCOUNTADMIN
- AWS S3 bucket avec données sources
- Fichiers sources :
  - `flux_liq_soins_20251217.csv`
  - `app_simulations_v1.json`
  - `contrats_famille_full.avro`

### Ordre d'exécution des scripts

```bash
# 1️⃣ Configuration initiale (1 seule fois)
snowsql -f 01_setup_environment.sql

# 2️⃣ Ingestion des données brutes dans Bronze
snowsql -f 02_ingestion_bronze.sql

# 3️⃣ Transformation et nettoyage dans Silver
snowsql -f 03_transformation_silver.sql

# 4️⃣ Création du datamart métier dans Gold
snowsql -f 04_datamart_gold.sql
```
---

## 📁 Structure du Projet

```
mutuelleprotect/
│
├── sql/
│   ├── 01_setup_environment.sql      # Setup Snowflake + S3
│   ├── 02_ingestion_bronze.sql       # Chargement données brutes
│   ├── 03_transformation_silver.sql  # Nettoyage + transformations
│   └── 04_datamart_gold.sql          # Vue métier finale
│
├── diagrams/
│   └── lineage.png     # Schéma de l'architecture
│
└── README.md                          # Ce fichier
```

---

## 🎯 Résultats Attendus

### Métriques de succès

✅ **Données chargées** :
- Bronze : ~10 000+ lignes dans RAW_SOINS
- Silver : ~8 500+ lignes après nettoyage
- Gold : 3 lignes (3 gammes de contrats)

✅ **Qualité** :
- 0 NIR en clair dans la base
- Dates futures exclues (0 lignes avec date > aujourd'hui)
- Doublons supprimés
- Incohérences code/praticien corrigées

✅ **Vue Gold opérationnelle** :
- Agrégations par gamme de contrat (ESSENTIEL, CONFORT, PREMIUM)
- Comparaison simulé vs réel
- KPIs calculés correctement

## 👨‍💻 Auteur

Projet réalisé dans le cadre de la formation **Data Engineering** - MutuelleProtect 2025

**Date** : Décembre 2025  
**Technologies** : Snowflake, AWS S3, SQL, AVRO, JSON

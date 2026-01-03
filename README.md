# 🏥 Projet MutuelleProtect - Pipeline AssurSanté 360

## 📌 Description du Projet

Pipeline de données pour analyser le **Reste à Charge (RAC)** des patients en croisant :
- 🏥 **Données de remboursements** : Prestations santé du mainframe (CSV Legacy, encodage ISO-8859-1)
- 📱 **Simulations digitales** : Logs de l'application mobile (JSON NDJSON)
- 📋 **Référentiel contrats** : Master data adhérents et bénéficiaires (AVRO)

**Entreprise fictive** : MutuelleProtect (similaire MGEN/Harmonie Mutuelle)

**Objectif métier** : Comparer le Reste à Charge réel des patients avec les simulations effectuées dans l'app mobile, segmenté par gamme de contrat.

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
                         │ Storage Integration (IAM Role)
                         ↓
┌─────────────────────────────────────────────────────────────┐
│              S3_MUTUELLE_STAGE (External Stage)             │
│  • Connexion sécurisée via IAM Role                         │
│  • Buckets : /soins/, /logs/, /contrats/                   │
└────────────────────────┬────────────────────────────────────┘
                         │ COPY INTO (Pipeline Batch Manuel)
         ┌───────────────┼───────────────┐
         │               │               │
         ↓               ↓               ↓
   ┌──────────┐   ┌──────────┐   ┌──────────┐
   │  /soins/ │   │  /logs/  │   │/contrats/│
   └────┬─────┘   └────┬─────┘   └────┬─────┘
        │              │              │
        │ Via table    │ TEXT brut    │ VARIANT
        │ temporaire   │              │
        ↓              ↓              ↓
┌─────────────────────────────────────────────────────────────┐
│                  BRONZE SCHEMA (RAW DATA)                   │
├─────────────────────────────────────────────────────────────┤
│  📊 RAW_SOINS          • NIR haché via staging temporaire  │
│                         • SHA-256 (64 caractères)          │
│                                                              │
│  📊 RAW_LOGS           • JSON stocké en STRING             │
│                         • Gère les lignes malformées       │
│                                                              │
│  📊 RAW_CONTRATS       • AVRO stocké en VARIANT            │
│                         • Contient array beneficiaries     │
└────────────────────────┬────────────────────────────────────┘
                         │ SQL Transformations
                         ↓
┌─────────────────────────────────────────────────────────────┐
│               SILVER SCHEMA (CLEANED DATA)                  │
├─────────────────────────────────────────────────────────────┤
│  ✨ SILVER_SOINS       • ID: soin_id (séquence)            │
│                         • Dates validées, RAC calculé       │
│                         • Code acte corrigé (CS/DEN/OPT)   │
│                         • Flags: is_suspicious, is_regularisation│
│                                                              │
│  ✨ SILVER_SIMULATIONS • ID: simulation_id (séquence)      │
│                         • JSON parsé, category=OPTICAL      │
│                         • Flag: is_orphan_simulation        │
│                                                              │
│  ✨ SILVER_CONTRATS    • ID: contrat_sk (séquence)         │
│                         • NIR main member haché (SHA-256)  │
│                         • Gammes: MGEN REFERENCE/ACCESS/INTEGRALE│
│                                                              │
│  ✨ SILVER_BENEFICIAIRES • ID: beneficiary_id (séquence)   │
│                          • Table de dimension (FLATTEN)    │
│                          • Relations: TITULAIRE/CONJOINT/ENFANT│
└────────────────────────┬────────────────────────────────────┘
                         │ Agrégation + Jointures
                         ↓
┌─────────────────────────────────────────────────────────────┐
│                  GOLD SCHEMA (DATAMART)                     │
├─────────────────────────────────────────────────────────────┤
│  💎 GOLD_ANALYSE_RAC_OPTIQUE                               │
│     • Agrégations par gamme de contrat                     │
│     • Comparaison prix simulé vs réel                      │
│     • Filtre: code_acte=OPT01, is_suspicious=FALSE         │
│     • KPIs: nb_prestations, RAC moyen, écart simulé/réel  │
└─────────────────────────────────────────────────────────────┘
```

---

## 📊 Dictionnaire des Données

### BRONZE.RAW_SOINS
| Colonne | Type | Description |
|---------|------|-------------|
| `id_prestation` | STRING | ID source (peut être dupliqué) |
| `nir_adherent_hash` | STRING(64) | NIR haché en SHA-256 dès l'ingestion |
| `date_acte` | STRING | Date au format DD/MM/YYYY |
| `code_acte` | STRING | Code CCAM (CS, OPT01, DEN05) |
| `montant_depense` | FLOAT | Montant total facturé |
| `base_remb_securite_sociale` | FLOAT | Base tarifaire Sécu |
| `montant_vers_ro` | FLOAT | Part Sécurité Sociale |
| `montant_vers_rc` | FLOAT | Part Mutuelle |
| `type_praticien` | STRING | GENERALISTE, DENTISTE, OPHTALMO |
| `_loaded_at` | TIMESTAMP | Date de chargement |

### SILVER.SILVER_SOINS
| Colonne | Type | Description |
|---------|------|-------------|
| `soin_id` | NUMBER | Clé technique unique (séquence) |
| `id_prestation` | STRING | ID source conservé |
| `nir_adherent_hash` | STRING(64) | NIR haché (jointure avec contrats) |
| `date_acte` | DATE | Date convertie et validée |
| `code_acte` | STRING | Code CORRIGÉ selon type_praticien |
| `montant_depense` | FLOAT | Montant en valeur absolue |
| `base_remb_securite_sociale` | FLOAT | BRSS en valeur absolue |
| `montant_vers_ro` | FLOAT | Remboursement RO en valeur absolue |
| `montant_vers_rc` | FLOAT | Remboursement RC en valeur absolue |
| `type_praticien` | STRING | Type de praticien normalisé |
| `reste_a_charge` | FLOAT | RAC = GREATEST(depense - (RO + RC), 0) |
| `is_suspicious` | BOOLEAN | TRUE si RAC était négatif avant correction |
| `is_regularisation` | BOOLEAN | TRUE si montants sources étaient négatifs |
| `_processed_at` | TIMESTAMP | Date de transformation |

### SILVER.SILVER_SIMULATIONS
| Colonne | Type | Description |
|---------|------|-------------|
| `simulation_id` | NUMBER | Clé technique unique (séquence) |
| `trace_id` | STRING | ID de trace |
| `contract_id` | STRING | ID du contrat (clé de jointure) |
| `user_hash` | STRING | Hash utilisateur |
| `action_type` | STRING | Type d'action (filtré: simulate_refund) |
| `category` | STRING | Catégorie (filtré: OPTICAL) |
| `equipment_price` | FLOAT | Prix simulé > 0 |
| `timestamp_utc` | TIMESTAMP | Date/heure de la simulation |
| `is_orphan_simulation` | BOOLEAN | TRUE si contract_id NULL (utilisateur non connecté) |
| `_processed_at` | TIMESTAMP | Date de transformation |

### SILVER.SILVER_CONTRATS
| Colonne | Type | Description |
|---------|------|-------------|
| `contrat_sk` | NUMBER | Clé technique unique (séquence) |
| `contract_id` | STRING | ID du contrat (clé de jointure) |
| `nir_main_member_hash` | STRING(64) | NIR titulaire haché SHA-256 |
| `offer_level` | STRING | Gamme : MGEN REFERENCE, ACCESS, INTEGRALE |
| `subscription_date` | DATE | Date de souscription ≤ aujourd'hui |
| `_processed_at` | TIMESTAMP | Date de transformation |

### SILVER.SILVER_BENEFICIAIRES
| Colonne | Type | Description |
|---------|------|-------------|
| `beneficiary_id` | NUMBER | Clé technique unique (séquence) |
| `contract_id` | STRING | ID du contrat (clé étrangère) |
| `first_name` | STRING | Prénom du bénéficiaire (normalisé) |
| `birth_year` | NUMBER | Année de naissance |
| `relation_type` | STRING | TITULAIRE, CONJOINT, ENFANT |
| `_processed_at` | TIMESTAMP | Date de transformation |

**Note** : Nous avons volontairement séparé les contrats et les bénéficiaires dès le niveau Silver afin de respecter la granularité métier. Cela évite toute perte d’information et explique les différences de volumétrie observées lorsque cette logique n’est pas appliquée.

### GOLD.GOLD_ANALYSE_RAC_OPTIQUE (Vue)
| Colonne | Type | Description |
|---------|------|-------------|
| `gamme_contrat` | STRING | Niveau d'offre (MGEN REFERENCE/ACCESS/INTEGRALE) |
| `nb_prestations_optique` | NUMBER | Nombre d'actes OPT01 remboursés |
| `prix_moyen_reel` | FLOAT | Prix moyen réel des prestations optiques (€) |
| `rac_moyen` | FLOAT | Reste à charge moyen pour le patient (€) |
| `nb_simulations` | NUMBER | Nombre de simulations effectuées dans l'app |
| `prix_moyen_simule` | FLOAT | Prix moyen simulé dans l'application (€) |
| `ecart_simule_vs_reel` | FLOAT | Différence (€) : prix_simule - prix_reel |

**Filtres appliqués** : `code_acte = 'OPT01'` ET `is_suspicious = FALSE`

---

## 🛡️ Stratégie de Qualité des Données

### Anomalies détectées et traitées

| Anomalie | Détection | Traitement | Flag |
|----------|-----------|------------|------|
| **Dates invalides** (ex: 00/00/0000) | `TRY_TO_DATE()` → NULL | Exclusion | - |
| **Dates futures** (ex: 2090) | `date > CURRENT_DATE()` | Exclusion | - |
| **Montants NULL** | Champs vides | Exclusion | - |
| **Montants négatifs** (régularisations) | `montant < 0` | `ABS()` + flag | `is_regularisation = TRUE` |
| **RAC négatif** | `depense - remb < 0` | `GREATEST(..., 0)` + flag | `is_suspicious = TRUE` |
| **Code/Praticien incohérent** | OPT01 par DENTISTE | Correction auto selon praticien | - |
| **Doublons exacts** | Même id + date + code + montant | Garde le dernier (`QUALIFY`) | - |
| **JSON malformé** | Parse error | Exclusion via `TRY_PARSE_JSON()` | - |
| **Simulation sans contrat** | `contract_id NULL` | Exclusion dans Silver | `is_orphan_simulation = TRUE` (si gardé) |

### Règles métier

#### Calcul du RAC (Reste à Charge)
```sql
reste_a_charge = GREATEST(
  montant_depense - (montant_vers_ro + montant_vers_rc),
  0
)
```
- Si RAC < 0 → forcé à 0 avec `is_suspicious = TRUE`

#### Correction automatique CODE_ACTE ↔ TYPE_PRATICIEN
```sql
CASE
  WHEN type_praticien = 'GENERALISTE' THEN 'CS'
  WHEN type_praticien = 'OPHTALMO'    THEN 'OPT01'
  WHEN type_praticien = 'DENTISTE'    THEN 'DEN05'
  ELSE code_acte
END
```

#### Gestion des JSON malformés
Le fichier `app_simulations_v1.json` contient **volontairement** des lignes corrompues.

**Stratégie** :
1. **Bronze** : Chargement en TEXT brut avec `TYPE = 'CSV'` + `FIELD_DELIMITER = 'NONE'`
   - Toutes les lignes chargées (même cassées)
2. **Silver** : Parsing avec `TRY_PARSE_JSON()`
   - Filtre `WHERE TRY_PARSE_JSON(raw_json_text) IS NOT NULL`
   - Lignes invalides automatiquement exclues

---

## 🔒 Sécurité & Conformité HDS

### Protection des données sensibles (RGPD/HDS)

✅ **NIR haché en SHA-256** dès l'ingestion (RAW_SOINS)

**Processus sécurisé** :
```sql
-- 1. Table TEMPORARY avec NIR en clair (session-only)
CREATE TEMPORARY TABLE RAW_SOINS_STAGING (nir_adherent STRING, ...);

-- 2. Chargement depuis S3
COPY INTO RAW_SOINS_STAGING FROM @s3_stage;

-- 3. Transfert avec hachage immédiat
INSERT INTO RAW_SOINS 
SELECT SHA2(nir_adherent, 256), ... FROM RAW_SOINS_STAGING;

-- 4. Destruction automatique de la table temporaire
DROP TABLE RAW_SOINS_STAGING;
```

**Garanties** :
- ✅ NIR en clair jamais dans une table permanente
- ✅ Table TEMPORARY invisible dans le lineage
- ✅ Pas de Time Travel sur les tables temporaires
- ✅ Hash SHA-256 irréversible (64 caractères)

✅ **Double hachage dans Silver**
- NIR patients : `nir_adherent_hash` (SILVER_SOINS)
- NIR titulaires : `nir_main_member_hash` (SILVER_CONTRATS)

✅ **Validation automatique**
```sql
-- Tous les hash doivent faire 64 caractères
SELECT COUNT(*) FROM RAW_SOINS WHERE LENGTH(nir_adherent_hash) != 64;
-- Résultat attendu : 0
```

✅ **Storage Integration AWS S3**
- Bucket chiffré AWS KMS
- IAM Role avec principe du moindre privilège
- Pas de credentials hardcodés

---

## 🚀 Exécution du Pipeline

### Type de pipeline
**Pipeline Batch Manuel** : Données chargées à la demande via `COPY INTO`.

### Prérequis
- Compte Snowflake (roles SYSADMIN + ACCOUNTADMIN)
- AWS S3 bucket configuré
- Fichiers sources dans S3 :
  - `flux_liq_soins_20251217.csv`
  - `app_simulations_v1.json`
  - `contrats_famille_full.avro`

### Ordre d'exécution

```bash
# 1️⃣ Setup environnement (une seule fois)
snowsql -f sql/01_setup_environment.sql

# 2️⃣ Ingestion Bronze
snowsql -f sql/02_ingestion_bronze.sql

# 3️⃣ Transformation Silver
snowsql -f sql/03_transformation_silver.sql

# 4️⃣ Datamart Gold
snowsql -f sql/04_datamart_gold.sql
```

### Vérifications post-exécution

```sql
-- Volumes par couche
SELECT 'BRONZE.RAW_SOINS' AS table_name, COUNT(*) FROM BRONZE.RAW_SOINS
UNION ALL
SELECT 'SILVER.SILVER_SOINS', COUNT(*) FROM SILVER.SILVER_SOINS
UNION ALL
SELECT 'SILVER.SILVER_SIMULATIONS', COUNT(*) FROM SILVER.SILVER_SIMULATIONS
UNION ALL
SELECT 'SILVER.SILVER_CONTRATS', COUNT(*) FROM SILVER.SILVER_CONTRATS
UNION ALL
SELECT 'SILVER.SILVER_BENEFICIAIRES', COUNT(*) FROM SILVER.SILVER_BENEFICIAIRES;

-- Sécurité NIR
SELECT 
  COUNT(*) AS total,
  COUNT(CASE WHEN LENGTH(nir_adherent_hash) = 64 THEN 1 END) AS hash_valides
FROM BRONZE.RAW_SOINS;

-- Vue Gold
SELECT * FROM GOLD.GOLD_ANALYSE_RAC_OPTIQUE ORDER BY gamme_contrat;
```

---

## 📁 Structure du Projet

```
mutuelleprotect/
│
├── sql/
│   ├── 01_setup_environment.sql      # Setup Snowflake + S3 Integration
│   ├── 02_ingestion_bronze.sql       # Chargement RAW avec hachage NIR
│   ├── 03_transformation_silver.sql  # Nettoyage + 4 tables Silver
│   └── 04_datamart_gold.sql          # Vue métier agrégée
│
├── diagrams/
│   └── lineage.png                   # Diagramme architecture
│
└── README.md                          # Documentation (ce fichier)
```

---

## 🎯 Résultats Obtenus

### Métriques de qualité

| Métrique | Valeur attendue |
|----------|-----------------|
| NIR en clair | 0 |
| Hash SHA-256 valides | 100% (64 caractères) |
| Dates futures exclues | 100% |
| Doublons supprimés | Oui (via QUALIFY) |
| JSON malformés exclus | Oui (via TRY_PARSE_JSON) |
| Codes actes corrigés | Selon type_praticien |
| RAC négatifs corrigés | Forcés à 0 + flag |

### Architecture finale

- **4 tables Silver** : SOINS, SIMULATIONS, CONTRATS, BENEFICIAIRES
- **1 vue Gold** : GOLD_ANALYSE_RAC_OPTIQUE
- **Modèle en étoile** avec CONTRATS comme dimension centrale
- **Jointures** : 
  - SOINS ↔ CONTRATS (via nir_adherent_hash)
  - SIMULATIONS ↔ CONTRATS (via contract_id)
  - BENEFICIAIRES ↔ CONTRATS (via contract_id)
---

## 👨‍💻 Auteur

**Entreprise fictive** : MutuelleProtect  
**Date** : Décembre 2025  
**Technologies** : Snowflake, AWS S3, SQL, AVRO, JSON, SHA-256.
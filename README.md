# Métro parisien : qualité de service réelle et qualité perçue

Les lignes de métro les plus fiables sont-elles aussi les mieux perçues par les voyageurs ? Ce projet confronte ce que vit réellement le réseau (incidents, interruptions, ponctualité, état du matériel) à ce qu'en pensent les usagers (enquêtes de perception d'Île-de-France Mobilités), ligne par ligne, sur 2024 et 2025.

➜ **[Ouvrir le tableau de bord Data Studio](https://datastudio.google.com/reporting/2a4ec486-8223-4c82-9c45-8d457566e603/page/p_t7uu5daz9d)**

*Projet de fin de formation du Bachelor Data Analyst du Wagon, réalisé en équipe de quatre en décembre 2026. Périmètre : les 16 lignes du métro parisien exploitées par la RATP.*

## Questions traitées

- Où et quand le réseau se bloque-t-il : quelles lignes, quelles heures, quels types d'incidents, combien de voyageurs touchés ?
- Comment chaque ligne se situe-t-elle sur la ponctualité, le temps passé en service normal et les indicateurs contractuels de qualité de service ?
- Quels facteurs vont de pair avec une bonne ou une mauvaise perception : les incidents, l'information voyageurs, la propreté, l'âge des rames, la conduite automatique, la qualité de l'air ?
- Quelles lignes sont mieux, ou moins bien, perçues que leur fiabilité ne le laisserait penser ?

## Le tableau de bord

| Partie | Contenu |
|---|---|
| **Introduction** | Vue d'ensemble : fréquentation et incidents par ligne |
| **1. Satisfaction des usagers** | Indicateur global de perception par ligne, évolution 2024-2025, domaines de qualité de service, matériel roulant |
| **2. Qualité de service** | Bulletin par ligne : incidents rapportés au trafic, temps en service normal, perturbé, bloqué ou en travaux, ponctualité face à l'objectif du contrat, matériel, qualité de l'air ; heures et périodes de tension |
| **3. Perception et réalité** | Mise en regard des deux classements, quadrants, corrélations, recommandations |

## Sources

| Source | Producteur | Utilisation |
|---|---|---|
| Historique des incidents et des statuts des lignes | [ratpstatus.fr](https://ratpstatus.fr) | 22 939 incidents métro uniques (23 avril 2024 – 17 novembre 2026), causes, durées, état de chaque ligne minute par minute |
| [Indicateurs de perception de la qualité de service](https://data.iledefrance-mobilites.fr) | Île-de-France Mobilités | Indicateur global de perception (IGP) par ligne et par année |
| [Indicateurs de qualité de service du parcours voyageur](https://data.iledefrance-mobilites.fr) | Île-de-France Mobilités | Taux de conformité trimestriels par domaine (accessibilité, contact, information, propreté, sûreté, ventes) et objectifs du contrat |
| [Ponctualité](https://data.iledefrance-mobilites.fr) | Île-de-France Mobilités | Ponctualité annuelle par ligne et objectif contractuel |
| [Validations sur le réseau ferré](https://data.iledefrance-mobilites.fr) (nombre et profils horaires) | Île-de-France Mobilités | 8,75 millions de lignes de validations par jour et par station, profils horaires |
| [Qualité de l'air dans le réseau](https://data.iledefrance-mobilites.fr) | Île-de-France Mobilités | Niveau de pollution de chaque station |
| Fréquentation annuelle par ligne et par tranche horaire | [OMNIL](https://www.omnil.fr) | Nombre de voyages par ligne, par type de jour et par tranche horaire |
| Matériel roulant du métro | Wikipédia | Type de rame par ligne, année de mise en service, conduite automatique, climatisation |

## Architecture des données

Toutes les données sont stockées dans **BigQuery** (région EU) et organisées en couches :

```mermaid
flowchart LR
    A["Sources brutes<br/>CSV, API, scraping"] --> B["RATP<br/>tables brutes et vues de nettoyage"]
    B --> C["RATP_Staging<br/>données nettoyées et typées (_int)"]
    C --> D["RATP_Intermediate<br/>tables dash_* prêtes pour les graphiques"]
    D --> E["Data Studio<br/>tableau de bord"]
```

- **`RATP`** : les tables telles que chargées et des premières vues de filtrage (métro seul, réseau RATP).
- **`RATP_Staging`** : les données nettoyées, avec des noms de colonnes et des types homogènes.
- **`RATP_Intermediate`** : une table `dash_*` par besoin du tableau de bord, pour que Data Studio n'ait plus aucun calcul lourd à faire.
- **`RATP_Sauvegarde`** : une copie des tables brutes avant toute transformation.

Le code SQL de chaque étape se trouve dans le dossier [`sql/`](sql).

## Méthodes appliquées

### 1. Nettoyage

- **Filtrage** sur le métro et la RATP (code réseau `110`, code transporteur `100` pour les validations) et sur la période étudiée.
- **Dédoublonnage** des incidents : un même incident peut apparaître plusieurs fois dans l'historique ; seule la dernière version de chaque `id_incident` est gardée (`QUALIFY ROW_NUMBER()`).
- **Durées manquantes** : quand la durée d'un incident n'est pas renseignée, elle est recalculée à partir des dates de début et de fin.
- **Conversion des nombres** publiés au format texte français (`97,5 %`) en nombres décimaux.
- **Avril 2024 exclu** des calculs mensuels : l'historique des incidents ne commence que le 23.

### 2. Une table de correspondance entre les lignes

Chaque source nomme les lignes à sa façon (« Métro 3 », « ligne 3 », « 3 », identifiant IDFM…). Une **table pont** (`pont_ligne`) relie ces libellés entre eux. Elle définit aussi des **groupes de lignes** : IDFM publie la perception et la ponctualité de la 3 avec la 3bis, et de la 7 avec la 7bis. Les comparaisons se font donc sur **14 groupes de lignes**, le détail sur 16 lignes.

### 3. Regroupement des causes d'incidents

L'historique compte 80 libellés de causes différents (« Bagage oublié », « Bagage oublié dans un train », « Malaise voyageur à bord du train »…). Ils ont été regroupés en **8 catégories** : exploitation, sécurité et sûreté, voyageurs, infrastructures, matériel roulant, travaux et maintenance, événements extérieurs et météo, mouvements sociaux.

### 4. Estimer la fréquentation mensuelle de chaque ligne

Aucune source ne publie le nombre de voyages par ligne et par mois. Il a été reconstitué en trois temps :

1. **Rattacher chaque station à ses lignes**, par identifiant de gare, à défaut par zone de correspondance.
2. **Répartir les validations des stations desservies par plusieurs lignes** au prorata du trafic annuel de chaque ligne (OMNIL). Pour le profil mensuel, les stations desservies par une seule ligne sont utilisées en priorité, car elles ne demandent aucune répartition.
3. **Appliquer ce profil au total annuel officiel** : voyages du mois = voyages annuels OMNIL × part du mois dans les validations de l'année. Pour 2026, sans total annuel publié, chaque mois est estimé à partir du même mois de 2025 multiplié par l'évolution des validations.

### 5. Indicateurs de qualité réelle

- **Incidents par million de voyages** : le nombre d'incidents est rapporté au trafic des mêmes mois, pour comparer équitablement une ligne très chargée et une petite ligne.
- **Temps en service normal** : part du temps où la ligne est au statut « OK », calculée à partir des durées de chaque statut (normal, perturbé, bloqué, travaux).
- **Ponctualité** : écart en points entre la ponctualité réalisée et l'objectif fixé par le contrat IDFM.
- **Qualité de service** : taux de conformité moyen de chacun des 6 domaines du contrat.
- **Qualité de l'air** : chaque station reçoit un score (faible = 0, moyenne = 1, élevée = 2), puis la moyenne donne une classe par ligne.
- **Matériel roulant** : un seul type de rame est retenu par ligne, le plus nombreux en service ; son âge est calculé depuis l'année de mise en service du modèle.

### 6. Quand et sur qui tombent les incidents

- **Calendrier** : chaque jour est classé en jour ouvrable, samedi ou dimanche et férié, pour calculer des moyennes par jour comparables.
- **Voyageurs exposés** : pour chaque incident, estimation du nombre de voyageurs qui circulaient sur la ligne à ce moment-là (part de la ligne dans le trafic du mois × voyages par heure sur le réseau pour ce type de jour et cette tranche horaire).
- **Profil horaire par ligne** : les validations heure par heure sont ramenées à 100 % de la journée, puis appliquées au volume journalier de chaque ligne.
- **Périodes rouges** : chaque mois, le taux d'incidents d'une ligne est comparé à sa propre médiane. Au-delà de 1,5 fois la médiane, le mois est « rouge » ; entre 1,2 et 1,5, « tendu » ; entre 0,8 et 1,2, « habituel » ; en dessous, « calme ».

### 7. Confronter perception et réalité

- **Deux classements** par année : fiabilité (incidents par million de voyages) et perception (IGP). L'**écart de perception** est la différence entre les deux rangs.
- **Quatre quadrants**, délimités par les médianes : *fiable et appréciée*, *fiable mais mal perçue*, *perturbée mais tolérée*, *perturbée et mal perçue*.
- **Corrélations de Spearman** entre l'IGP et chaque indicateur. BigQuery n'ayant pas de fonction dédiée, les valeurs sont converties en rangs (rang moyen en cas d'égalité), puis corrélées avec `CORR`. Un lien est jugé net quand le test de Student dépasse 2,18, soit p < 0,05 pour 14 lignes.

## Principaux résultats

- **La perception suit la modernité des lignes plus que leur taux d'incidents.** Sur les 14 groupes de lignes, l'IGP est nettement lié à la conduite automatique (ρ = +0,67 en 2024 comme en 2025) et à l'âge du matériel (ρ = −0,61 en 2024, −0,79 en 2025). En 2025, l'information voyageurs ressort aussi (ρ = +0,82). Le lien avec les incidents par million de voyages reste faible et non significatif (ρ = −0,27 puis −0,33).
- **Les lignes 1 et 14** (automatiques) sont les plus fiables et les mieux perçues les deux années.
- **La ligne 13** est dernière à la fois en fiabilité et en perception, en 2024 comme en 2025.
- **La ligne 11** est l'écart le plus marquant : 13e sur 14 en fiabilité en 2025, mais 3e en perception. Elle roule avec des rames récentes (MP14).
- **Les lignes 7-7bis et 10**, à l'inverse, sont parmi les plus fiables mais parmi les moins bien perçues : leurs rames ont plus de 45 ans.
- Sur la période, l'exploitation est la première cause d'incidents (8 658), devant la sécurité et la sûreté (5 012) et les incidents liés aux voyageurs (3 719).

## Limites

- **14 groupes de lignes seulement** : les corrélations portent sur peu de points et ne prouvent aucune causalité.
- **Fréquentation estimée** : le nombre de voyages par ligne et par mois est reconstitué, pas mesuré. Pour 2026, c'est une projection, et les incidents de juillet à novembre 2026 n'ont pas encore de fréquentation associée.
- **Qualité de l'air** : il s'agit d'une photographie sans date, appliquée à toutes les années.
- **Matériel roulant** : un seul type de rame par ligne, alors que certaines lignes en font circuler plusieurs.
- **Incidents** : l'historique ne couvre que les incidents publiés par l'exploitant, à partir d'avril 2024.

## Structure du dépôt

```
sql/
├── 01_nettoyage_sources.sql            vues de filtrage et de nettoyage des tables brutes
├── 02_frequentation_par_ligne.sql      rattachement des stations et estimation des voyages mensuels
├── 03_tables_dashboard.sql             tables dash_* utilisées par le tableau de bord
└── 04_vues_complementaires.sql         qualité de l'air, profil horaire, évolution de la perception
```

## Outils

BigQuery (SQL), Google Colab (Python) pour l'unification des fichiers de validations, Data Studio pour le tableau de bord.

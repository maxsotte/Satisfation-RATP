-- =====================================================================
-- 04 · Vues complémentaires du tableau de bord
-- =====================================================================


-- ---------------------------------------------------------------------
-- Classement des lignes selon la qualité de l'air dans leurs stations
-- Score par station : faible = 0, moyenne = 1, élevée = 2
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW `ratp-projet-515215.RATP_Staging.Vue_classement_qualite_de_lair` AS
WITH stations AS (
  SELECT
    ligne,
    nom_arret,
    niveau_de_pollution,
    CASE niveau_de_pollution
      WHEN 'FAIBLE'  THEN 0
      WHEN 'MOYENNE' THEN 1
      WHEN 'ELEVE'   THEN 2
    END AS score_air
  FROM `ratp-projet-515215.RATP_Staging.IDFM_qualite-de-lair-dans-le-reseau-de-transport-francilien_int`
)
SELECT
  ligne,
  COUNT(score_air)              AS nb_stations_notees,
  COUNTIF(score_air = 0)        AS nb_faible,
  COUNTIF(score_air = 1)        AS nb_moyenne,
  COUNTIF(score_air = 2)        AS nb_elevee,
  COUNTIF(score_air IS NULL)    AS nb_non_notees,
  SUM(score_air)                AS score_total,
  ROUND(AVG(score_air), 2)      AS score_moyen,
  CASE
    WHEN ROUND(AVG(score_air), 2) < 0.5 THEN 'Plutôt faible'
    WHEN ROUND(AVG(score_air), 2) <= 1  THEN 'Plutôt moyenne'
    ELSE 'Plutôt élevée'
  END                           AS classe_air,
  RANK() OVER (ORDER BY AVG(score_air)) AS rang_air
FROM stations
GROUP BY ligne
ORDER BY score_moyen, ligne;


-- ---------------------------------------------------------------------
-- dash_traf_j : voyageurs estimés par ligne, type de jour et heure (2025)
-- 1. Rapprochement des stations des profils horaires et de la qualité
--    de l'air (noms normalisés : sans accents ni ponctuation)
-- 2. Profil horaire moyen par ligne, ramené à 100 % sur 24 h
-- 3. Volume journalier par ligne : total annuel OMNIL réparti sur
--    251 jours ouvrés, 52 samedis et 62 dimanches et fériés, pondérés
--    par le trafic relatif de chaque type de jour
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW `ratp-projet-515215.RATP_Intermediate.dash_traf_j` AS
WITH
mapping_stations AS (
  SELECT DISTINCT
    p.libelle_arret AS nom_profil,
    q.nom_arret AS nom_air,
    q.ligne
  FROM `ratp-projet-515215.RATP_Staging.IDFM_profil_fer` p
  JOIN `ratp-projet-515215.RATP_Staging.IDFM_qualite-de-lair-dans-le-reseau-de-transport-francilien_int` q
    ON UPPER(REGEXP_REPLACE(NORMALIZE(q.nom_arret, NFD), r'\pM|[^a-zA-Z0-9]', ''))
     = UPPER(REGEXP_REPLACE(NORMALIZE(p.libelle_arret, NFD), r'\pM|[^a-zA-Z0-9]', ''))
),
profil_ligne_brut AS (
  SELECT
    m.ligne,
    CASE
      WHEN p.categorie_jour IN ('JOHV', 'JOVS') THEN 'Jour ouvré'
      WHEN p.categorie_jour IN ('SAHV', 'SAVS') THEN 'Samedi'
      WHEN p.categorie_jour = 'DIJFP' THEN 'Dimanche'
    END AS type_jour,
    CAST(p.heure_debut AS INT64) AS heure,
    AVG(p.pourcentage_validation) AS pct_moyen_brut
  FROM `ratp-projet-515215.RATP_Staging.IDFM_profil_fer` p
  JOIN mapping_stations m
    ON p.libelle_arret = m.nom_profil
  WHERE p.annee = 2025
    AND p.tranche_horaire != 'ND'
    AND p.heure_debut IS NOT NULL
  GROUP BY 1, 2, 3
),
profil_ligne_norm AS (
  SELECT
    ligne,
    type_jour,
    heure,
    pct_moyen_brut / SUM(pct_moyen_brut) OVER (PARTITION BY ligne, type_jour) AS part_horaire
  FROM profil_ligne_brut
),
omnil_jour_totaux AS (
  SELECT
    CASE
      WHEN type_jour = 'Jour ouvrable' THEN 'Jour ouvré'
      ELSE type_jour
    END AS type_jour,
    SUM(voyages_milliers) * 1000 AS voyages_jour_reseau
  FROM `ratp-projet-515215.RATP_Staging.OMNIL_journalier_metro_tranche_horaire_int`
  WHERE annee = 2025
  GROUP BY 1
),
ratios_jours AS (
  SELECT
    MAX(CASE WHEN type_jour = 'Samedi' THEN voyages_jour_reseau END) /
      MAX(CASE WHEN type_jour = 'Jour ouvré' THEN voyages_jour_reseau END) AS ratio_sa,
    MAX(CASE WHEN type_jour = 'Dimanche' THEN voyages_jour_reseau END) /
      MAX(CASE WHEN type_jour = 'Jour ouvré' THEN voyages_jour_reseau END) AS ratio_di
  FROM omnil_jour_totaux
),
volumes_journaliers_ligne AS (
  SELECT
    a.ligne,
    'Jour ouvré' AS type_jour,
    (a.voyages_millions * 1000000) / (251 + 52 * r.ratio_sa + 62 * r.ratio_di) AS voyages_par_jour
  FROM `ratp-projet-515215.RATP_Staging.OMNIL_annuel_voyages_metro_ligne_int` a
  CROSS JOIN ratios_jours r
  WHERE a.annee = 2025

  UNION ALL

  SELECT
    a.ligne,
    'Samedi' AS type_jour,
    ((a.voyages_millions * 1000000) / (251 + 52 * r.ratio_sa + 62 * r.ratio_di)) * r.ratio_sa AS voyages_par_jour
  FROM `ratp-projet-515215.RATP_Staging.OMNIL_annuel_voyages_metro_ligne_int` a
  CROSS JOIN ratios_jours r
  WHERE a.annee = 2025

  UNION ALL

  SELECT
    a.ligne,
    'Dimanche' AS type_jour,
    ((a.voyages_millions * 1000000) / (251 + 52 * r.ratio_sa + 62 * r.ratio_di)) * r.ratio_di AS voyages_par_jour
  FROM `ratp-projet-515215.RATP_Staging.OMNIL_annuel_voyages_metro_ligne_int` a
  CROSS JOIN ratios_jours r
  WHERE a.annee = 2025
)
SELECT
  v.ligne,
  v.type_jour,
  p.heure,
  CONCAT(CAST(p.heure AS STRING), 'h - ', CAST(p.heure + 1 AS STRING), 'h') AS tranche_1h,
  CAST(FLOOR(p.heure / 2) * 2 AS INT64) AS heure_debut_2h,
  CONCAT(
    LPAD(CAST(CAST(FLOOR(p.heure / 2) * 2 AS INT64) AS STRING), 2, '0'), 'h-',
    LPAD(CAST(CAST(FLOOR(p.heure / 2) * 2 + 2 AS INT64) AS STRING), 2, '0'), 'h'
  ) AS tranche_2h,
  ROUND(v.voyages_par_jour * p.part_horaire, 0) AS voyageurs_estimes_1h,
  ROUND(p.part_horaire * 100, 2) AS pct_journee_1h
FROM volumes_journaliers_ligne v
JOIN profil_ligne_norm p
  ON v.ligne = p.ligne
  AND v.type_jour = p.type_jour
ORDER BY
  CAST(REGEXP_EXTRACT(v.ligne, r'\d+') AS INT64),
  v.ligne,
  CASE v.type_jour WHEN 'Jour ouvré' THEN 1 WHEN 'Samedi' THEN 2 ELSE 3 END,
  p.heure;


-- ---------------------------------------------------------------------
-- dash_qs_indicateurs : chaque indicateur de qualité de service, par
-- trimestre, face à l'objectif du contrat
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW `ratp-projet-515215.RATP_Intermediate.dash_qs_indicateurs` AS
SELECT
  annee,
  trimestre,
  ligne AS ligne_groupe,
  SAFE_CAST(REGEXP_EXTRACT(ligne, r'(\d+)') AS INT64) AS ordre_ligne,
  thematique,
  indicateur,
  SAFE_CAST(REPLACE(resultat_indicateurs_en_pourcentage, ',', '.') AS FLOAT64) AS score_indicateur,
  SAFE_CAST(REPLACE(objectif_reference_contrat, ',', '.') AS FLOAT64) AS objectif_contrat
FROM `ratp-projet-515215.RATP_Staging.IDFM_indicateurs-qualite-service-parcours-voyageur`
WHERE mode = 'Métro'
  AND SAFE_CAST(REPLACE(resultat_indicateurs_en_pourcentage, ',', '.') AS FLOAT64) IS NOT NULL;


-- ---------------------------------------------------------------------
-- dash_periodes_rouges_cat : périodes rouges détaillées par catégorie
-- Une ligne par groupe de lignes × mois × catégorie d'incident
-- (grille complète, 0 si aucun incident). voyages_millions est répété
-- sur chaque catégorie : utiliser AVG dans Data Studio.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW `ratp-projet-515215.RATP_Intermediate.dash_periodes_rouges_cat` AS
WITH categories AS (
  SELECT DISTINCT categorie_incident
  FROM `ratp-projet-515215.RATP_Intermediate.dash_incidents`
  WHERE categorie_incident IS NOT NULL
),
incidents_cat AS (
  SELECT ligne_groupe, DATE_TRUNC(mois, MONTH) AS mois, categorie_incident,
         COUNT(DISTINCT id_incident) AS nb_incidents
  FROM `ratp-projet-515215.RATP_Intermediate.dash_incidents`
  GROUP BY 1, 2, 3
)
SELECT
  p.ligne_groupe,
  p.ordre_ligne,
  p.mois,
  c.categorie_incident,
  COALESCE(i.nb_incidents, 0) AS nb_incidents,
  p.voyages_millions,
  p.voyages_extrapoles
FROM `ratp-projet-515215.RATP_Intermediate.dash_periodes_rouges` p
CROSS JOIN categories c
LEFT JOIN incidents_cat i
  ON i.ligne_groupe = p.ligne_groupe
 AND i.mois = p.mois
 AND i.categorie_incident = c.categorie_incident;


-- ---------------------------------------------------------------------
-- evol_sat : évolution de l'indicateur global de perception 2024 → 2025
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW `ratp-projet-515215.RATP_Intermediate.evol_sat` AS
SELECT
  ligne_groupe,
  AVG(CASE WHEN annee = 2024 THEN igp END) AS igp_2024,
  AVG(CASE WHEN annee = 2025 THEN igp END) AS igp_2025,
  AVG(CASE WHEN annee = 2025 THEN igp END)
  - AVG(CASE WHEN annee = 2024 THEN igp END) AS ecart_24_25
FROM `ratp-projet-515215.RATP_Intermediate.dash_ligne_annee`
WHERE annee IN (2024, 2025)
GROUP BY ligne_groupe;

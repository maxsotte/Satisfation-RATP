-- =====================================================================
-- 03 · Tables du tableau de bord (dataset RATP_Intermediate)
-- Une table dash_* par besoin du tableau de bord, construite à partir
-- des données nettoyées de RATP_Staging. Data Studio lit ces tables
-- directement, sans calcul lourd.
-- =====================================================================


-- ---------------------------------------------------------------------
-- dash_calendrier
-- Un jour par ligne, du premier au dernier incident, avec son type
-- (jour ouvrable, samedi, dimanche ou férié). Sert à compter les jours
-- pour les moyennes par jour.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ratp-projet-515215.RATP_Intermediate.dash_calendrier` AS
WITH bornes AS (
  SELECT
    MIN(DATE(date_de_d__but_de_l_incident)) AS debut,
    MAX(DATE(date_de_d__but_de_l_incident)) AS fin
  FROM `ratp-projet-515215.RATP_Staging.Github_historique_incidents`
),
feries AS (
  SELECT d FROM UNNEST([
    DATE '2024-01-01', DATE '2024-04-01', DATE '2024-05-01', DATE '2024-05-08', DATE '2024-05-09', DATE '2024-05-20',
    DATE '2024-07-14', DATE '2024-08-15', DATE '2024-11-01', DATE '2024-11-11', DATE '2024-12-25',
    DATE '2025-01-01', DATE '2025-04-21', DATE '2025-05-01', DATE '2025-05-08', DATE '2025-05-29', DATE '2025-06-09',
    DATE '2025-07-14', DATE '2025-08-15', DATE '2025-11-01', DATE '2025-11-11', DATE '2025-12-25',
    DATE '2026-01-01', DATE '2026-04-06', DATE '2026-05-01', DATE '2026-05-08', DATE '2026-05-14', DATE '2026-05-25',
    DATE '2026-07-14', DATE '2026-08-15', DATE '2026-11-01', DATE '2026-11-11', DATE '2026-12-25'
  ]) AS d
)
SELECT
  j AS date_jour,
  EXTRACT(YEAR FROM j) AS annee,
  DATE_TRUNC(j, MONTH) AS mois,
  CASE
    WHEN j IN (SELECT d FROM feries) OR EXTRACT(DAYOFWEEK FROM j) = 1 THEN 'Dimanche'
    WHEN EXTRACT(DAYOFWEEK FROM j) = 7 THEN 'Samedi'
    ELSE 'Jour ouvrable'
  END AS type_jour
FROM bornes, UNNEST(GENERATE_DATE_ARRAY(debut, fin)) AS j;


-- ---------------------------------------------------------------------
-- dash_incidents
-- Un incident par ligne, avec sa catégorie, son type de jour, sa tranche
-- horaire, un indicateur « heure de pointe en semaine » et une estimation
-- du nombre de voyageurs exposés.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ratp-projet-515215.RATP_Intermediate.dash_incidents` AS
WITH inc AS (
  SELECT
    i.id_incident,
    i.ligne,
    p.ligne_groupe,
    CAST(REGEXP_EXTRACT(p.ligne_groupe, r'\d+') AS INT64) AS ordre_ligne,
    i.origine_incident,
    COALESCE(i.categorie_incident, 'Non classé') AS categorie_incident,   -- 14 incidents sans catégorie
    DATE(i.date_de_d__but_de_l_incident) AS date_jour,
    EXTRACT(HOUR FROM i.date_de_d__but_de_l_incident) AS heure
  FROM `ratp-projet-515215.RATP_Staging.Github_historique_incidents_categories_aggregees` AS i
  JOIN `ratp-projet-515215.RATP_Staging.pont_ligne_int` AS p USING (ligne)
),
part_ligne AS (
  -- part de chaque ligne dans le trafic du mois
  SELECT
    p.ligne_groupe,
    v.mois,
    SUM(v.voyages_estimes) / SUM(SUM(v.voyages_estimes)) OVER (PARTITION BY v.mois) AS part_trafic
  FROM `ratp-projet-515215.RATP_Staging.voyageurs_mensuels_metro_ligne_int` AS v
  JOIN `ratp-projet-515215.RATP_Staging.pont_ligne_int` AS p USING (ligne)
  GROUP BY p.ligne_groupe, v.mois
),
profil AS (
  -- voyages par heure sur tout le réseau, par type de jour et tranche horaire
  SELECT
    annee,
    type_jour,
    tranche_horaire,
    voyages_milliers * 1000
      / CASE heure_debut WHEN 0 THEN 0.5 WHEN 6 THEN 4 WHEN 10 THEN 6 WHEN 16 THEN 4 ELSE 5.25 END
      AS voyages_par_heure_reseau
  FROM `ratp-projet-515215.RATP_Staging.OMNIL_journalier_metro_tranche_horaire_int`
),
inc2 AS (
  SELECT
    inc.*,
    c.annee,
    c.mois,
    c.type_jour,
    CASE
      WHEN inc.heure < 3 THEN 'après 20h'
      WHEN inc.heure < 6 THEN 'avant 6h'
      WHEN inc.heure < 10 THEN 'de 6h à 10h'
      WHEN inc.heure < 16 THEN 'de 10h à 16h'
      WHEN inc.heure < 20 THEN 'de 16h à 20h'
      ELSE 'après 20h'
    END AS tranche_horaire
  FROM inc
  JOIN `ratp-projet-515215.RATP_Intermediate.dash_calendrier` AS c USING (date_jour)
)
SELECT
  inc2.*,
  inc2.type_jour = 'Jour ouvrable' AND inc2.heure IN (7, 8, 9, 17, 18, 19) AS en_pointe_semaine,
  pl.part_trafic * pr.voyages_par_heure_reseau AS voyageurs_exposes
FROM inc2
LEFT JOIN part_ligne AS pl USING (ligne_groupe, mois)
LEFT JOIN profil AS pr
  ON pr.annee = LEAST(inc2.annee, 2025)
 AND pr.type_jour = inc2.type_jour
 AND pr.tranche_horaire = inc2.tranche_horaire;


-- ---------------------------------------------------------------------
-- dash_ligne_annee : la table maîtresse
-- Une ligne par groupe de lignes et par année (14 × 2 = 28 lignes), avec
-- tous les indicateurs côte à côte, les rangs, l'écart de perception
-- et le quadrant.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ratp-projet-515215.RATP_Intermediate.dash_ligne_annee` AS
WITH lignes AS (
  SELECT DISTINCT
    ligne_groupe,
    CAST(REGEXP_EXTRACT(ligne_groupe, r'\d+') AS INT64) AS ordre_ligne
  FROM `ratp-projet-515215.RATP_Staging.pont_ligne_int`
),
annees AS (
  SELECT annee FROM UNNEST([2024, 2025]) AS annee
),
igp AS (
  SELECT ligne_groupe, annee, resultat AS igp
  FROM `ratp-projet-515215.RATP_Staging.IDFM_indicateurs_de_perception_qs_1`
),
incidents AS (
  SELECT ligne_groupe, annee, COUNT(*) AS nb_incidents
  FROM `ratp-projet-515215.RATP_Intermediate.dash_incidents`
  GROUP BY ligne_groupe, annee
),
voyages AS (
  -- voyages des seuls mois couverts par l'historique des incidents
  SELECT p.ligne_groupe, v.annee, SUM(v.voyages_estimes) / 1e6 AS voyages_millions
  FROM `ratp-projet-515215.RATP_Staging.voyageurs_mensuels_metro_ligne_int` AS v
  JOIN `ratp-projet-515215.RATP_Staging.pont_ligne_int` AS p USING (ligne)
  WHERE v.dans_periode_incidents
  GROUP BY p.ligne_groupe, v.annee
),
statuts AS (
  SELECT
    p.ligne_groupe,
    EXTRACT(YEAR FROM s.date_date) AS annee,
    SUM(IF(s.statut = 'OK', s.duree_s, 0)) / SUM(s.duree_s) AS part_service_normal
  FROM (
    SELECT
      ligne,
      statut,
      date_date,
      TIMESTAMP_DIFF(SAFE_CAST(date_de_fin_du_statut AS TIMESTAMP),
                     SAFE_CAST(date_de_d__but_du_statut AS TIMESTAMP), SECOND) AS duree_s
    FROM `ratp-projet-515215.RATP_Staging.Github_historique_statuts`
  ) AS s
  JOIN `ratp-projet-515215.RATP_Staging.pont_ligne_int` AS p USING (ligne)
  GROUP BY p.ligne_groupe, annee
),
ponctualite AS (
  SELECT ligne_groupe, annee, ecart_objectif_pts
  FROM `ratp-projet-515215.RATP_Staging.IDFM_ponctualite_annuelle_int`
),
qs_domaines AS (
  -- la colonne « ligne » de cette table contient déjà les groupes (ligne 3-3bis…)
  SELECT
    ligne AS ligne_groupe,
    annee,
    thematique,
    AVG(SAFE_CAST(REPLACE(REPLACE(resultat_indicateurs_en_pourcentage, '%', ''), ',', '.') AS FLOAT64)) AS score
  FROM `ratp-projet-515215.RATP_Staging.IDFM_indicateurs-qualite-service-parcours-voyageur`
  GROUP BY ligne, annee, thematique
),
qs AS (
  SELECT
    ligne_groupe,
    annee,
    AVG(score) AS qs_moyenne,
    MAX(IF(thematique = 'Information voyageurs', score, NULL)) AS qs_information,
    MAX(IF(thematique = 'Propreté', score, NULL)) AS qs_proprete
  FROM qs_domaines
  GROUP BY ligne_groupe, annee
),
air AS (
  -- photo sans date : même valeur pour toutes les années
  SELECT
    p.ligne_groupe,
    AVG(CASE a.niveau_de_pollution WHEN 'FAIBLE' THEN 0 WHEN 'MOYENNE' THEN 1 WHEN 'ELEVE' THEN 2 END) AS score_air
  FROM `ratp-projet-515215.RATP_Staging.IDFM_qualite-de-lair-dans-le-reseau-de-transport-francilien_int` AS a
  JOIN `ratp-projet-515215.RATP_Staging.pont_ligne_int` AS p USING (ligne)
  GROUP BY p.ligne_groupe
),
rames AS (
  -- un matériel par ligne : le plus nombreux en service (hors déploiement), à défaut le plus ancien
  SELECT
    p.ligne_groupe,
    w.materiel_roulant,
    w.mise_en_service_type,
    w.conduite_automatique
  FROM `ratp-projet-515215.RATP_Staging.Wikipedia_rames_metro_int` AS w
  JOIN `ratp-projet-515215.RATP_Staging.pont_ligne_int` AS p USING (ligne)
  WHERE w.statut != 'Déploiement en cours'
  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY p.ligne_groupe
    ORDER BY w.rames_sur_la_ligne DESC NULLS LAST, w.mise_en_service_type
  ) = 1
),
assemble AS (
  SELECT
    a.annee,
    l.ligne_groupe,
    l.ordre_ligne,
    igp.igp,
    inc.nb_incidents,
    inc.nb_incidents / v.voyages_millions AS incidents_par_m_voyages,
    st.part_service_normal,
    po.ecart_objectif_pts AS ecart_ponctualite_pts,
    qs.qs_moyenne,
    qs.qs_information,
    qs.qs_proprete,
    air.score_air,
    r.materiel_roulant,
    a.annee - r.mise_en_service_type AS age_materiel,
    r.conduite_automatique
  FROM lignes AS l
  CROSS JOIN annees AS a
  LEFT JOIN igp USING (ligne_groupe, annee)
  LEFT JOIN incidents AS inc USING (ligne_groupe, annee)
  LEFT JOIN voyages AS v USING (ligne_groupe, annee)
  LEFT JOIN statuts AS st USING (ligne_groupe, annee)
  LEFT JOIN ponctualite AS po USING (ligne_groupe, annee)
  LEFT JOIN qs USING (ligne_groupe, annee)
  LEFT JOIN air USING (ligne_groupe)
  LEFT JOIN rames AS r USING (ligne_groupe)
),
rangs AS (
  SELECT
    *,
    RANK() OVER (PARTITION BY annee ORDER BY incidents_par_m_voyages) AS rang_fiabilite,
    RANK() OVER (PARTITION BY annee ORDER BY igp DESC) AS rang_igp,
    PERCENTILE_CONT(incidents_par_m_voyages, 0.5) OVER (PARTITION BY annee) AS mediane_incidents,
    PERCENTILE_CONT(igp, 0.5) OVER (PARTITION BY annee) AS mediane_igp
  FROM assemble
)
SELECT
  *,
  rang_fiabilite - rang_igp AS ecart_perception,
  CASE
    WHEN incidents_par_m_voyages <= mediane_incidents AND igp >= mediane_igp THEN 'Fiable et appréciée'
    WHEN incidents_par_m_voyages <= mediane_incidents THEN 'Fiable mais mal perçue'
    WHEN igp >= mediane_igp THEN 'Perturbée mais tolérée'
    ELSE 'Perturbée et mal perçue'
  END AS quadrant
FROM rangs;


-- ---------------------------------------------------------------------
-- dash_ligne_detail : source du bulletin de la page « Qualité de service »
-- Une ligne par année et par ligne de métro, 3bis et 7bis comprises
-- (16 × 2 = 32 lignes). ordre_ligne vaut 3,5 pour la 3bis et 7,5 pour
-- la 7bis, pour qu'elles se rangent juste après leur ligne.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ratp-projet-515215.RATP_Intermediate.dash_ligne_detail` AS
WITH lignes AS (
  SELECT
    ligne,
    ligne_groupe,
    CAST(REGEXP_EXTRACT(ligne, r'\d+') AS INT64) + IF(ENDS_WITH(ligne, 'bis'), 0.5, 0) AS ordre_ligne
  FROM `ratp-projet-515215.RATP_Staging.pont_ligne_int`
),
annees AS (
  SELECT annee FROM UNNEST([2024, 2025]) AS annee
),
incidents AS (
  SELECT ligne, annee, COUNT(*) AS nb_incidents
  FROM `ratp-projet-515215.RATP_Intermediate.dash_incidents`
  GROUP BY ligne, annee
),
voyages AS (
  -- voyages des seuls mois couverts par l'historique des incidents
  SELECT ligne, annee, SUM(voyages_estimes) / 1e6 AS voyages_millions
  FROM `ratp-projet-515215.RATP_Staging.voyageurs_mensuels_metro_ligne_int`
  WHERE dans_periode_incidents
  GROUP BY ligne, annee
),
statuts AS (
  SELECT
    ligne,
    EXTRACT(YEAR FROM date_date) AS annee,
    SUM(IF(statut = 'OK', duree_s, 0)) / SUM(duree_s) AS part_service_normal,
    SUM(IF(statut = 'PB', duree_s, 0)) / SUM(duree_s) AS part_perturbe,
    SUM(IF(statut = 'BQ', duree_s, 0)) / SUM(duree_s) AS part_bloque,
    SUM(IF(statut = 'TX', duree_s, 0)) / SUM(duree_s) AS part_travaux
  FROM (
    SELECT
      ligne,
      statut,
      date_date,
      TIMESTAMP_DIFF(SAFE_CAST(date_de_fin_du_statut AS TIMESTAMP),
                     SAFE_CAST(date_de_d__but_du_statut AS TIMESTAMP), SECOND) AS duree_s
    FROM `ratp-projet-515215.RATP_Staging.Github_historique_statuts`
  )
  GROUP BY ligne, annee
),
ponctualite AS (
  -- publiée par groupe : 3 et 3bis ont la même valeur, comme 7 et 7bis
  SELECT ligne_groupe, annee, performance_cumulee_pct, objectif_contrat_pct, ecart_objectif_pts, objectif_atteint
  FROM `ratp-projet-515215.RATP_Staging.IDFM_ponctualite_annuelle_int`
),
rames AS (
  -- un matériel par ligne : le plus nombreux en service (hors déploiement), à défaut le plus ancien
  SELECT
    ligne,
    materiel_roulant,
    roulement,
    mise_en_service_type,
    conduite_automatique,
    climatise,
    remplacement_prevu
  FROM `ratp-projet-515215.RATP_Staging.Wikipedia_rames_metro_int`
  WHERE statut != 'Déploiement en cours'
  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY ligne
    ORDER BY rames_sur_la_ligne DESC NULLS LAST, mise_en_service_type
  ) = 1
),
air AS (
  -- photo sans date : même valeur pour toutes les années
  SELECT
    ligne,
    COUNTIF(niveau_de_pollution = 'FAIBLE') AS nb_stations_faible,
    COUNTIF(niveau_de_pollution = 'MOYENNE') AS nb_stations_moyenne,
    COUNTIF(niveau_de_pollution = 'ELEVE') AS nb_stations_elevee,
    COUNTIF(niveau_de_pollution NOT IN ('FAIBLE', 'MOYENNE', 'ELEVE')) AS nb_stations_non_notees,
    AVG(CASE niveau_de_pollution WHEN 'FAIBLE' THEN 0 WHEN 'MOYENNE' THEN 1 WHEN 'ELEVE' THEN 2 END) AS score_air
  FROM `ratp-projet-515215.RATP_Staging.IDFM_qualite-de-lair-dans-le-reseau-de-transport-francilien_int`
  GROUP BY ligne
)
SELECT
  a.annee,
  l.ligne,
  l.ligne_groupe,
  l.ordre_ligne,
  inc.nb_incidents,
  v.voyages_millions,
  inc.nb_incidents / v.voyages_millions AS incidents_par_m_voyages,
  st.part_service_normal,
  1 - st.part_service_normal AS part_hors_service_normal,
  st.part_perturbe,
  st.part_bloque,
  st.part_travaux,
  po.performance_cumulee_pct AS ponctualite_pct,
  po.objectif_contrat_pct AS objectif_ponctualite_pct,
  po.ecart_objectif_pts AS ecart_ponctualite_pts,
  po.objectif_atteint,
  r.materiel_roulant,
  r.roulement,
  r.mise_en_service_type,
  a.annee - r.mise_en_service_type AS age_materiel,
  IF(r.conduite_automatique, 'Oui', 'Non') AS conduite_automatique,
  CASE r.climatise WHEN TRUE THEN 'Oui' WHEN FALSE THEN 'Non' ELSE 'Non renseignée' END AS climatisation,
  r.remplacement_prevu,
  air.nb_stations_faible,
  air.nb_stations_moyenne,
  air.nb_stations_elevee,
  air.nb_stations_non_notees,
  air.score_air,
  CASE
    WHEN ROUND(air.score_air, 2) < 0.5 THEN 'Plutôt faible'
    WHEN ROUND(air.score_air, 2) <= 1 THEN 'Plutôt moyenne'
    ELSE 'Plutôt élevée'
  END AS classe_air
FROM lignes AS l
CROSS JOIN annees AS a
LEFT JOIN incidents AS inc ON inc.ligne = l.ligne AND inc.annee = a.annee
LEFT JOIN voyages AS v ON v.ligne = l.ligne AND v.annee = a.annee
LEFT JOIN statuts AS st ON st.ligne = l.ligne AND st.annee = a.annee
LEFT JOIN ponctualite AS po ON po.ligne_groupe = l.ligne_groupe AND po.annee = a.annee
LEFT JOIN rames AS r ON r.ligne = l.ligne
LEFT JOIN air ON air.ligne = l.ligne;


-- ---------------------------------------------------------------------
-- dash_qs_domaines
-- Une ligne par année, groupe de lignes et domaine de qualité de service
-- (accessibilité, contact, information, propreté, sûreté, ventes), avec
-- le taux de conformité moyen.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ratp-projet-515215.RATP_Intermediate.dash_qs_domaines` AS
SELECT
  annee,
  ligne AS ligne_groupe,
  CAST(REGEXP_EXTRACT(ligne, r'\d+') AS INT64) AS ordre_ligne,
  thematique,
  LOGICAL_OR(valeur_de_groupe) AS valeur_de_groupe,
  AVG(SAFE_CAST(REPLACE(REPLACE(resultat_indicateurs_en_pourcentage, '%', ''), ',', '.') AS FLOAT64)) AS score
FROM `ratp-projet-515215.RATP_Staging.IDFM_indicateurs-qualite-service-parcours-voyageur`
GROUP BY annee, ligne, thematique;


-- ---------------------------------------------------------------------
-- dash_periodes_rouges
-- Taux d'incidents par ligne et par mois, comparé à la médiane de la
-- ligne, avec un niveau Calme / Habituel / Tendu / Rouge.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ratp-projet-515215.RATP_Intermediate.dash_periodes_rouges` AS
WITH inc AS (
  SELECT ligne_groupe, ordre_ligne, mois, COUNT(*) AS nb_incidents
  FROM `ratp-projet-515215.RATP_Intermediate.dash_incidents`
  GROUP BY ligne_groupe, ordre_ligne, mois
),
voy AS (
  SELECT
    p.ligne_groupe,
    v.mois,
    SUM(v.voyages_estimes) / 1e6 AS voyages_millions,
    LOGICAL_OR(v.est_extrapole) AS voyages_extrapoles
  FROM `ratp-projet-515215.RATP_Staging.voyageurs_mensuels_metro_ligne_int` AS v
  JOIN `ratp-projet-515215.RATP_Staging.pont_ligne_int` AS p USING (ligne)
  GROUP BY p.ligne_groupe, v.mois
),
taux AS (
  SELECT
    inc.ligne_groupe,
    inc.ordre_ligne,
    inc.mois,
    inc.nb_incidents,
    voy.voyages_millions,
    voy.voyages_extrapoles,
    inc.nb_incidents / voy.voyages_millions AS taux_incidents
  FROM inc
  JOIN voy USING (ligne_groupe, mois)
  WHERE inc.mois >= DATE '2024-05-01'   -- avril 2024 incomplet (début le 23)
),
mediane AS (
  SELECT DISTINCT
    ligne_groupe,
    PERCENTILE_CONT(taux_incidents, 0.5) OVER (PARTITION BY ligne_groupe) AS mediane_ligne
  FROM taux
)
SELECT
  t.*,
  m.mediane_ligne,
  t.taux_incidents / m.mediane_ligne AS ratio_mediane,
  CASE
    WHEN t.taux_incidents / m.mediane_ligne > 1.5 THEN 'Rouge'
    WHEN t.taux_incidents / m.mediane_ligne > 1.2 THEN 'Tendu'
    WHEN t.taux_incidents / m.mediane_ligne >= 0.8 THEN 'Habituel'
    ELSE 'Calme'
  END AS niveau
FROM taux AS t
JOIN mediane AS m USING (ligne_groupe);


-- ---------------------------------------------------------------------
-- dash_heures
-- Nombre d'incidents par année, ligne, type de jour et heure, avec le
-- nombre de jours de ce type dans l'année.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ratp-projet-515215.RATP_Intermediate.dash_heures` AS
WITH jours AS (
  SELECT annee, type_jour, COUNT(*) AS nb_jours
  FROM `ratp-projet-515215.RATP_Intermediate.dash_calendrier`
  GROUP BY annee, type_jour
)
SELECT
  i.annee,
  i.ligne_groupe,
  i.type_jour,
  CASE i.type_jour
    WHEN 'Jour ouvrable' THEN '1 · Semaine'
    WHEN 'Samedi' THEN '2 · Samedi'
    ELSE '3 · Dimanche et fériés'
  END AS jour_affichage,
  i.heure,
  COUNT(*) AS nb_incidents,
  j.nb_jours
FROM `ratp-projet-515215.RATP_Intermediate.dash_incidents` AS i
JOIN jours AS j USING (annee, type_jour)
GROUP BY i.annee, i.ligne_groupe, i.type_jour, jour_affichage, i.heure, j.nb_jours;


-- ---------------------------------------------------------------------
-- dash_risque
-- Incidents et voyages OMNIL par année, type de jour et tranche horaire
-- (réseau entier, 2024 et 2025).
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ratp-projet-515215.RATP_Intermediate.dash_risque` AS
WITH jours AS (
  SELECT annee, type_jour, COUNT(*) AS nb_jours
  FROM `ratp-projet-515215.RATP_Intermediate.dash_calendrier`
  GROUP BY annee, type_jour
),
inc AS (
  SELECT annee, type_jour, tranche_horaire, COUNT(*) AS nb_incidents
  FROM `ratp-projet-515215.RATP_Intermediate.dash_incidents`
  GROUP BY annee, type_jour, tranche_horaire
)
SELECT
  o.annee,
  o.type_jour,
  CASE o.type_jour
    WHEN 'Jour ouvrable' THEN '1 · Semaine'
    WHEN 'Samedi' THEN '2 · Samedi'
    ELSE '3 · Dimanche et fériés'
  END AS jour_affichage,
  o.tranche_horaire,
  o.heure_debut,
  inc.nb_incidents,
  o.voyages_milliers * j.nb_jours / 1000 AS voyages_millions
FROM `ratp-projet-515215.RATP_Staging.OMNIL_journalier_metro_tranche_horaire_int` AS o
JOIN jours AS j USING (annee, type_jour)
JOIN inc USING (annee, type_jour, tranche_horaire);


-- ---------------------------------------------------------------------
-- dash_exposition
-- Incidents, incidents en pointe et voyageurs exposés par année et ligne.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ratp-projet-515215.RATP_Intermediate.dash_exposition` AS
SELECT
  annee,
  ligne_groupe AS ligne,          -- nom différent exprès : la commande « Ligne » ne filtre pas ce tableau
  ordre_ligne,
  COUNT(*) AS nb_incidents,
  COUNTIF(en_pointe_semaine) AS nb_incidents_pointe,
  SUM(voyageurs_exposes) AS voyageurs_exposes
FROM `ratp-projet-515215.RATP_Intermediate.dash_incidents`
WHERE voyageurs_exposes IS NOT NULL   -- incidents de juillet à novembre 2026 : pas encore de voyages
GROUP BY annee, ligne_groupe, ordre_ligne;


-- ---------------------------------------------------------------------
-- dash_correlations
-- Une ligne par année et par indicateur, avec la corrélation de rang
-- (Spearman) entre cet indicateur et l'IGP sur les 14 lignes.
-- BigQuery n'a pas de fonction Spearman : chaque valeur est transformée
-- en rang (rang moyen en cas d'égalité), puis la corrélation classique
-- CORR est calculée entre les rangs, ce qui revient au même.
-- lien_net vaut true quand le lien est statistiquement net
-- (t de Student > 2,18, soit p < 0,05 pour 14 lignes).
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ratp-projet-515215.RATP_Intermediate.dash_correlations` AS
WITH base AS (
  SELECT
    annee,
    igp,
    CAST(incidents_par_m_voyages AS FLOAT64) AS incidents_par_m_voyages,
    CAST(part_service_normal AS FLOAT64) AS part_service_normal,
    CAST(ecart_ponctualite_pts AS FLOAT64) AS ecart_ponctualite_pts,
    CAST(qs_moyenne AS FLOAT64) AS qs_moyenne,
    CAST(qs_information AS FLOAT64) AS qs_information,
    CAST(qs_proprete AS FLOAT64) AS qs_proprete,
    CAST(score_air AS FLOAT64) AS score_air,
    CAST(age_materiel AS FLOAT64) AS age_materiel,
    CAST(IF(conduite_automatique, 1, 0) AS FLOAT64) AS conduite_automatique
  FROM `ratp-projet-515215.RATP_Intermediate.dash_ligne_annee`
  WHERE igp IS NOT NULL
),
long AS (
  SELECT annee, igp, indicateur, valeur
  FROM base
  UNPIVOT (valeur FOR indicateur IN (
    incidents_par_m_voyages, part_service_normal, ecart_ponctualite_pts, qs_moyenne,
    qs_information, qs_proprete, score_air, age_materiel, conduite_automatique))
),
rangs AS (
  -- rang moyen en cas d'égalité, comme dans la corrélation de Spearman
  SELECT
    annee,
    indicateur,
    (RANK() OVER (PARTITION BY annee, indicateur ORDER BY valeur)
      + COUNT(*) OVER (PARTITION BY annee, indicateur) + 1
      - RANK() OVER (PARTITION BY annee, indicateur ORDER BY valeur DESC)) / 2 AS rang_valeur,
    (RANK() OVER (PARTITION BY annee, indicateur ORDER BY igp)
      + COUNT(*) OVER (PARTITION BY annee, indicateur) + 1
      - RANK() OVER (PARTITION BY annee, indicateur ORDER BY igp DESC)) / 2 AS rang_igp
  FROM long
)
SELECT
  annee,
  indicateur,
  CASE indicateur
    WHEN 'incidents_par_m_voyages' THEN 'Incidents / M voyages'
    WHEN 'part_service_normal' THEN 'Temps en service normal'
    WHEN 'ecart_ponctualite_pts' THEN 'Ponctualité vs objectif'
    WHEN 'qs_moyenne' THEN 'QS, moyenne des 6 domaines'
    WHEN 'qs_information' THEN 'Information voyageurs (QS)'
    WHEN 'qs_proprete' THEN 'Propreté (QS)'
    WHEN 'score_air' THEN "Pollution de l'air (score)"
    WHEN 'age_materiel' THEN 'Âge du matériel'
    WHEN 'conduite_automatique' THEN 'Conduite automatique'
  END AS libelle,
  COUNT(*) AS nb_lignes,
  CORR(rang_valeur, rang_igp) AS rho,
  ABS(CORR(rang_valeur, rang_igp)) * SQRT((COUNT(*) - 2) / (1 - POW(CORR(rang_valeur, rang_igp), 2))) > 2.18 AS lien_net
FROM rangs
GROUP BY annee, indicateur;

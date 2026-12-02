// Outils partagés par les DAO PostgreSQL.
// Toutes les requêtes sont PARAMÉTRÉES ($1, $2...) : les valeurs ne sont jamais
// collées dans le texte SQL, ce qui empêche toute injection SQL.
import { Position } from '../../models/Position';
import { Ordre } from '../../models/Ordre';

export async function lignes(db, sql, params = []) {
  return (await db.query(sql, params)).rows;
}

export async function ligne(db, sql, params = []) {
  return (await db.query(sql, params)).rows[0] ?? null;
}

// Positions de la vue v_position, avec leurs ordres (la RLS filtre les deux)
export async function positionsAvecOrdres(db, where, params) {
  const positions = await lignes(db, `SELECT * FROM v_position WHERE ${where} ORDER BY date_ouverture DESC`, params);
  if (!positions.length) return [];
  const ordres = await lignes(
    db,
    'SELECT * FROM ordre WHERE position_id = ANY($1) ORDER BY horodatage, id',
    [positions.map((p) => p.id)]
  );
  return positions.map(
    (p) => new Position({ ...p, ordres: ordres.filter((o) => o.position_id === p.id).map((o) => new Ordre(o)) })
  );
}

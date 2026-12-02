import { StatsDao } from '../StatsDao';
import { LigneClassement, StatsToken } from '../../models/Stats';
import { lignes } from './outils';

export class PgStatsDao extends StatsDao {
  constructor(ctx, db) { super(ctx); this.db = db; }

  // Vue matérialisée : lecture instantanée, rafraîchie toutes les 10 s par le moteur
  async classement() {
    const rows = await lignes(this.db, 'SELECT * FROM mv_classement ORDER BY rang, pseudo');
    return rows.map((r) => new LigneClassement(r));
  }

  async statsTokens() {
    return (await lignes(this.db, 'SELECT * FROM v_stats_token ORDER BY token_id')).map((r) => new StatsToken(r));
  }

  // Seul le rôle moteur a le droit d'appeler cette procédure
  async rafraichirClassement() {
    await this.db.query('CALL rafraichir_classement()');
  }
}

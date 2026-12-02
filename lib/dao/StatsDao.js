import { Dao } from './Dao';

/** Interface de lecture des indicateurs (futures vues matérialisées). */
export class StatsDao extends Dao {
  async classement() { this.nonImplemente('classement'); }
  async statsTokens() { this.nonImplemente('statsTokens'); }
  /** Moteur : recalcul du classement (REFRESH de la vue matérialisée) */
  async rafraichirClassement() { this.nonImplemente('rafraichirClassement'); }
}

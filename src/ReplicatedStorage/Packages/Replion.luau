local REQUIRED_MODULE = require(script.Parent._index["wally#UpliftGames wally-index#ytrev replion@2.0.1"]["replion"])

export type ServerReplion<T = any> = REQUIRED_MODULE.ServerReplion<T>
export type ClientReplion<T = any> = REQUIRED_MODULE.ClientReplion<T>

return REQUIRED_MODULE